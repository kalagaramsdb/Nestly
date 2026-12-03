/****** Object:  StoredProcedure [dbo].[USP_Admin_Edit_Delete_Gate]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  18-Nov-2026
-- Modified:
-- Modified:
-- Description:  Updates or soft-deletes (status = 'D') a gate that belongs to a society.
--               Flow:
--                 1. Normalize and validate the request parameters.
--                 2. Validate the admin session (dbo.fn_ValidateAdminSession).
--                 3. Resolve the society (super admin: @socid, society admin: mapped society).
--                 4. Check society restriction, role permission and society state.
--                 5. Inside a transaction: lock the gate row, apply UPDATE / DELETE,
--                    write an audit row to dbo.Niv_Admin_Audit_Logs (success only), COMMIT.
--                 6. On any unexpected error: ROLLBACK, write a row to dbo.Niv_Error_Log,
--                    return HTTP 500 with a reference id (internal details are never exposed).
--
-- Parameters:   @session_token  Admin session token.
--               @socid          Society id (mandatory for super admin; ignored for society admins).
--               @gate_name      New gate name        (UPDATE only).
--               @gatetype       New gate type        (UPDATE only).
--               @gateloclat     New latitude         (UPDATE only).
--               @gateloclong    New longitude        (UPDATE only).
--               @ipadd          Caller IP address (max 45 chars, matches audit column).
--               @dinfo          Caller device / user agent.
--               @gateid         Gate to update / delete.
--               @action         'UPDATE' or 'DELETE'.
--
-- Returns:      A single NVARCHAR(MAX) column named [response] holding JSON:
--               {
--                 "success"   : true | false,
--                 "statusCode": 200 | 400 | 401 | 403 | 404 | 409 | 500,
--                 "message"   : "Human readable message",
--                 "data"      : { gateId, societyId, ... } | null,
--                 "error"     : { "code": "...", "field": "..." } | null,
--                 "meta"      : { "referenceId": "<guid>", "timestamp": "<UTC ISO-8601>" }
--               }
--
-- HTTP status codes used:
--               200 OK                     Operation succeeded
--               400 Bad Request            Validation failure
--               401 Unauthorized           Missing / invalid / expired session
--               403 Forbidden              No permission / society not allowed / admin not mapped
--               404 Not Found              Gate not found (or not in the society)
--               409 Conflict               Society inactive / gate already inactive
--               500 Internal Server Error  Unexpected failure (details in dbo.Niv_Error_Log)
--
-- Change log:
--   18-Nov-2026  Venkata Ramana  Rewritten.
--                - FIX: UPDATE / DELETE logic ran even when validation had already failed and
--                  overwrote the status code. Business logic now runs only when @StatusCode = 200.
--                - FIX: duplicate "gateid" check (the socid check was never executed). Replaced by
--                  a proper @socid validation for super admin.
--                - FIX: success path returned ErrorCode = 'VALIDATION_ERROR'; now no error object.
--                - FIX: "already deleted" check was unreachable (gate was read with status = 'A'
--                  only). Gate is now read irrespective of status and evaluated explicitly.
--                - FIX: gate was compared with the client supplied @socid; now compared with the
--                  server-resolved society so a society admin cannot act on another society.
--                - FIX: permission check used ids (3,23,43,63) while the unused table variable held
--                  (1,21,41,61); the unused table was removed and the enforced ids are kept.
--                - FIX: @ipadd is VARCHAR(500) but audit column is VARCHAR(45); length validated.
--                - FIX: NOLOCK dirty reads replaced by UPDLOCK/ROWLOCK/HOLDLOCK inside a transaction.
--                - FIX: procedure returned nothing; now returns a JSON response.
--                - Added TRY/CATCH, BEGIN/COMMIT/ROLLBACK TRAN, SET XACT_ABORT ON.
--                - Added audit logging (dbo.Niv_Admin_Audit_Logs) and error logging (dbo.Niv_Error_Log).
--                - Standard HTTP status codes; corrected spelling ("deactive" -> "inactive" etc.).
--                - Normalized formatting, casing, schema qualification and indentation.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Admin_Edit_Delete_Gate]
(
    @session_token VARCHAR(MAX),
    @socid         BIGINT        = 0,
    @gate_name     VARCHAR(100)  = NULL,
    @gatetype      VARCHAR(100)  = NULL,
    @gateloclat    VARCHAR(100)  = NULL,
    @gateloclong   VARCHAR(100)  = NULL,
    @ipadd         VARCHAR(500),
    @dinfo         VARCHAR(500),
    @gateid        BIGINT,
    @action        VARCHAR(50)
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;  -- Any run-time error aborts the transaction and forces a rollback
    ---------------------------------------------------------------------------
    -- 1. Variable declarations
    ---------------------------------------------------------------------------
    -- Response state
    DECLARE @StatusCode  INT              = 200;
    DECLARE @ErrorCode   VARCHAR(50)      = NULL;
    DECLARE @ErrorField  VARCHAR(100)     = NULL;
    DECLARE @Message     NVARCHAR(2048)   = N'';
    DECLARE @ReferenceId UNIQUEIDENTIFIER = NEWID();   -- Also used as trace_id in Niv_Error_Log
    DECLARE @Now         DATETIME         = GETDATE();
    -- Configuration / constants
    DECLARE @PassPhrase   VARCHAR(100) = 'KTS';        -- NOTE: move out of code when possible
    DECLARE @SuperAdminId BIGINT       = 21;
    DECLARE @BlockedSocId BIGINT       = 1;            -- Society not allowed to perform gate operations
    DECLARE @ModuleName   VARCHAR(100) = 'Gate Management';
    DECLARE @EntityType   VARCHAR(50)  = 'Gate';
    -- Session validation results
    DECLARE @RoleId      BIGINT       = NULL;
    DECLARE @AdminId     BIGINT       = NULL;
    DECLARE @FnErrorCode INT          = NULL;
    DECLARE @FnErrorMsg  VARCHAR(500) = NULL;
    -- Society resolution
    DECLARE @ResolvedSocId BIGINT = NULL;
    -- Gate location (lat/long stored together as JSON)
    DECLARE @Lat         DECIMAL(9,6)  = NULL;
    DECLARE @Lng         DECIMAL(9,6)  = NULL;
    DECLARE @GateLocJson NVARCHAR(200) = NULL;
    -- Existing gate values (read under lock, used for validation and audit "old value")
    DECLARE @GateSocId    BIGINT        = NULL;
    DECLARE @GateStatus   VARCHAR(5)    = NULL;
    DECLARE @OldGateName  VARCHAR(100)  = NULL;
    DECLARE @OldGateType  VARCHAR(100)  = NULL;
    DECLARE @OldGateLoc   NVARCHAR(MAX) = NULL;
    -- JSON payloads
    DECLARE @OldValueJson NVARCHAR(MAX) = NULL;
    DECLARE @NewValueJson NVARCHAR(MAX) = NULL;
    DECLARE @DataJson     NVARCHAR(MAX) = NULL;
    DECLARE @ErrorJson    NVARCHAR(MAX) = NULL;
    DECLARE @MetaJson     NVARCHAR(MAX) = NULL;
    -- Error capture (CATCH block)
    DECLARE @ErrNumber  INT            = NULL;
    DECLARE @ErrMessage NVARCHAR(4000) = NULL;
    DECLARE @ErrLine    INT            = NULL;
    DECLARE @ErrProc    NVARCHAR(400)  = NULL;
    BEGIN TRY
        -----------------------------------------------------------------------
        -- 2. Normalize inputs
        -----------------------------------------------------------------------
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        SET @gate_name     = LTRIM(RTRIM(ISNULL(@gate_name, '')));
        SET @gatetype      = LTRIM(RTRIM(ISNULL(@gatetype, '')));
        SET @gateloclat    = LTRIM(RTRIM(ISNULL(@gateloclat, '')));
        SET @gateloclong   = LTRIM(RTRIM(ISNULL(@gateloclong, '')));
        SET @action        = UPPER(LTRIM(RTRIM(ISNULL(@action, ''))));
        SET @socid         = ISNULL(@socid, 0);
        SET @gateid        = ISNULL(@gateid, 0);
        -----------------------------------------------------------------------
        -- 3. Common validation (400)
        -----------------------------------------------------------------------
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'session_token';
            SET @Message    = N'Session token is required.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'ip_address';
            SET @Message    = N'IP address is required.';
        END
        ELSE IF LEN(@ipadd) > 45   -- Niv_Admin_Audit_Logs.ip_address is VARCHAR(45)
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'ip_address';
            SET @Message    = N'IP address is invalid. Maximum length is 45 characters.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'device_info';
            SET @Message    = N'Device information is required.';
        END
        ELSE IF @action NOT IN ('UPDATE', 'DELETE')
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'action';
            SET @Message    = N'Invalid action. Allowed actions are UPDATE and DELETE.';
        END
        ELSE IF @gateid <= 0
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'gateid';
            SET @Message    = CASE WHEN @action = 'DELETE'
                                   THEN N'Please provide a valid gate ID to delete.'
                                   ELSE N'Valid gate ID is required.'
                              END;
        END;
        -----------------------------------------------------------------------
        -- 4. UPDATE specific validation (400)
        -----------------------------------------------------------------------
        IF @StatusCode = 200 AND @action = 'UPDATE'
        BEGIN
            IF @gate_name = ''
            BEGIN
                SET @StatusCode = 400;
                SET @ErrorCode  = 'VALIDATION_ERROR';
                SET @ErrorField = 'gate_name';
                SET @Message    = N'Gate name is required.';
            END
            ELSE IF @gatetype = ''
            BEGIN
                SET @StatusCode = 400;
                SET @ErrorCode  = 'VALIDATION_ERROR';
                SET @ErrorField = 'gate_type';
                SET @Message    = N'Gate type is required.';
            END
            ELSE IF @gateloclat = ''
            BEGIN
                SET @StatusCode = 400;
                SET @ErrorCode  = 'VALIDATION_ERROR';
                SET @ErrorField = 'gate_location_lat';
                SET @Message    = N'Gate latitude is required.';
            END
            ELSE IF @gateloclong = ''
            BEGIN
                SET @StatusCode = 400;
                SET @ErrorCode  = 'VALIDATION_ERROR';
                SET @ErrorField = 'gate_location_long';
                SET @Message    = N'Gate longitude is required.';
            END
            ELSE
            BEGIN
                SET @Lat = TRY_CAST(@gateloclat AS DECIMAL(9,6));
                SET @Lng = TRY_CAST(@gateloclong AS DECIMAL(9,6));
                IF @Lat IS NULL OR @Lat NOT BETWEEN -90 AND 90
                BEGIN
                    SET @StatusCode = 400;
                    SET @ErrorCode  = 'VALIDATION_ERROR';
                    SET @ErrorField = 'gate_location_lat';
                    SET @Message    = N'Latitude must be a valid number between -90 and 90.';
                END
                ELSE IF @Lng IS NULL OR @Lng NOT BETWEEN -180 AND 180
                BEGIN
                    SET @StatusCode = 400;
                    SET @ErrorCode  = 'VALIDATION_ERROR';
                    SET @ErrorField = 'gate_location_long';
                    SET @Message    = N'Longitude must be a valid number between -180 and 180.';
                END
                ELSE
                BEGIN
                    SET @GateLocJson =
                    (
                        SELECT @Lat AS lat, @Lng AS [long]
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                    );
                END
            END
        END;
        -----------------------------------------------------------------------
        -- 5. Session validation (401 / 403)
        -----------------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @RoleId      = v.RoleId,
                   @AdminId     = v.AdminUserId,
                   @FnErrorCode = v.ErrorCode,
                   @FnErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @Now) AS v;
            IF @FnErrorCode IS NULL
            BEGIN
                SET @StatusCode = 401;
                SET @ErrorCode  = 'UNAUTHORIZED';
                SET @ErrorField = 'session_token';
                SET @Message    = N'Invalid or expired session.';
            END
            ELSE IF @FnErrorCode <> 200
            BEGIN
                SET @StatusCode = CASE WHEN @FnErrorCode BETWEEN 400 AND 499
                                       THEN @FnErrorCode
                                       ELSE 401
                                  END;
                SET @ErrorCode  = CASE WHEN @StatusCode = 403 THEN 'FORBIDDEN' ELSE 'UNAUTHORIZED' END;
                SET @ErrorField = 'session_token';
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
            END
            ELSE IF @AdminId IS NULL OR @RoleId IS NULL
            BEGIN
                SET @StatusCode = 401;
                SET @ErrorCode  = 'UNAUTHORIZED';
                SET @ErrorField = 'session_token';
                SET @Message    = N'Invalid or expired session.';
            END
        END;
        -----------------------------------------------------------------------
        -- 6. Resolve the society
        --    Super admin  : society comes from the request (@socid).
        --    Society admin: society comes from the admin mapping; @socid is ignored.
        -----------------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            IF @AdminId = @SuperAdminId
            BEGIN
                IF @socid <= 0
                BEGIN
                    SET @StatusCode = 400;
                    SET @ErrorCode  = 'VALIDATION_ERROR';
                    SET @ErrorField = 'society_id';
                    SET @Message    = N'Please select a society.';
                END
                ELSE
                BEGIN
                    SET @ResolvedSocId = @socid;
                END
            END
            ELSE
            BEGIN
                SELECT @ResolvedSocId = au.society_id
                FROM   dbo.Niv_Admin_Users AS au
                WHERE  au.admin_user_id = @AdminId
                  AND  au.is_active     = 'A';
                IF @ResolvedSocId IS NULL
                BEGIN
                    SET @StatusCode = 403;
                    SET @ErrorCode  = 'FORBIDDEN';
                    SET @ErrorField = 'society_id';
                    SET @Message    = N'Your account is not mapped to an active society.';
                END
            END
        END;
        -----------------------------------------------------------------------
        -- 7. Society restriction (403)
        --    Checked on the resolved society, so it applies to both the super
        --    admin (@socid = 1) and a society admin mapped to society 1.
        -----------------------------------------------------------------------
        IF @StatusCode = 200 AND @ResolvedSocId = @BlockedSocId
        BEGIN
            SET @StatusCode = 403;
            SET @ErrorCode  = 'FORBIDDEN';
            SET @ErrorField = 'society_id';
            SET @Message    = N'Gate operations are not allowed for this society.';
        END;
        -----------------------------------------------------------------------
        -- 8. Permission check (403)
        -----------------------------------------------------------------------
        IF  @StatusCode = 200
        AND NOT EXISTS (SELECT 1
                        FROM   dbo.Niv_Role_Permissions AS rp
                        WHERE  rp.role_id       = @RoleId
                          AND  rp.permission_id IN (3, 23, 43, 63))
        BEGIN
            SET @StatusCode = 403;
            SET @ErrorCode  = 'FORBIDDEN';
            SET @ErrorField = NULL;
            SET @Message    = N'You are not allowed to perform this operation.';
        END;
        -----------------------------------------------------------------------
        -- 9. Society state check (409)
        -----------------------------------------------------------------------
        IF  @StatusCode = 200
        AND NOT EXISTS (SELECT 1
                        FROM   dbo.Niv_Society_Registrations AS sr
                        WHERE  sr.soc_id   = @ResolvedSocId
                          AND  sr.isactive = 'A')
        BEGIN
            SET @StatusCode = 409;
            SET @ErrorCode  = 'CONFLICT';
            SET @ErrorField = 'society_id';
            SET @Message    = N'The selected society is not in an active state.';
        END;
        -----------------------------------------------------------------------
        -- 10. Business operation (single transaction)
        -----------------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            BEGIN TRANSACTION;
            -- Read the gate under an update lock so no concurrent change can slip in
            SELECT @GateSocId   = g.soc_id,
                   @GateStatus  = g.status,
                   @OldGateName = g.gate_name,
                   @OldGateType = g.gate_type,
                   @OldGateLoc  = g.location
            FROM   dbo.Niv_Gate_Details AS g WITH (UPDLOCK, ROWLOCK, HOLDLOCK)
            WHERE  g.gate_id = @gateid;
            IF @GateSocId IS NULL
            BEGIN
                SET @StatusCode = 404;
                SET @ErrorCode  = 'NOT_FOUND';
                SET @ErrorField = 'gateid';
                SET @Message    = N'Gate not found.';
            END
            ELSE IF @GateSocId <> @ResolvedSocId
            BEGIN
                -- 404 (not 403) so the existence of gates in other societies is not revealed
                SET @StatusCode = 404;
                SET @ErrorCode  = 'NOT_FOUND';
                SET @ErrorField = 'gateid';
                SET @Message    = N'Gate not found in the selected society.';
            END
            ELSE IF @GateStatus <> 'A'
            BEGIN
                SET @StatusCode = 409;
                SET @ErrorCode  = 'CONFLICT';
                SET @ErrorField = 'gateid';
                SET @Message    = CASE WHEN @action = 'DELETE'
                                       THEN N'The selected gate is already in an inactive state.'
                                       ELSE N'The selected gate is inactive and cannot be updated.'
                                  END;
            END
            ELSE
            BEGIN
                -- Old value snapshot for the audit trail
                SET @OldValueJson =
                (
                    SELECT @OldGateName AS gate_name,
                           @OldGateType AS gate_type,
                           JSON_QUERY(CASE WHEN ISJSON(@OldGateLoc) = 1 THEN @OldGateLoc END) AS [location],
                           @GateStatus  AS [status]
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                );
                IF @action = 'UPDATE'
                BEGIN
                    UPDATE dbo.Niv_Gate_Details WITH (ROWLOCK)
                    SET    gate_name = @gate_name,
                           gate_type = @gatetype,
                           location  = @GateLocJson
                    WHERE  gate_id   = @gateid
                      AND  soc_id    = @ResolvedSocId
                      AND  status    = 'A';
                    SET @NewValueJson =
                    (
                        SELECT @gate_name AS gate_name,
                               @gatetype  AS gate_type,
                               JSON_QUERY(@GateLocJson) AS [location],
                               'A'        AS [status]
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                    );
                    SET @DataJson =
                    (
                        SELECT @gateid        AS gateId,
                               @ResolvedSocId AS societyId,
                               @gate_name     AS gateName,
                               @gatetype      AS gateType,
                               @Lat           AS latitude,
                               @Lng           AS longitude,
                               'A'            AS [status]
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                    );
                    SET @Message = N'Gate updated successfully.';
                END
                ELSE -- DELETE (soft delete)
                BEGIN
                    UPDATE dbo.Niv_Gate_Details WITH (ROWLOCK)
                    SET    status  = 'D'
                    WHERE  gate_id = @gateid
                      AND  soc_id  = @ResolvedSocId
                      AND  status  = 'A';
                    SET @NewValueJson =
                    (
                        SELECT @OldGateName AS gate_name,
                               @OldGateType AS gate_type,
                               JSON_QUERY(CASE WHEN ISJSON(@OldGateLoc) = 1 THEN @OldGateLoc END) AS [location],
                               'D'          AS [status]
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                    );
                    SET @DataJson =
                    (
                        SELECT @gateid        AS gateId,
                               @ResolvedSocId AS societyId,
                               'D'            AS [status]
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                    );
                    SET @Message = N'Gate deleted successfully.';
                END;
                -- Audit trail: written only when the operation succeeded (HTTP 200)
                INSERT INTO dbo.Niv_Admin_Audit_Logs
                (
                    admin_user_id, society_id, action,  module_name, entity_type,
                    entity_id,     old_value_json,      new_value_json,
                    ip_address,    user_agent,          created_at
                )
                VALUES
                (
                    @AdminId,      @ResolvedSocId, @action,       @ModuleName, @EntityType,
                    @gateid,       @OldValueJson,  @NewValueJson,
                    @ipadd,        @dinfo,         @Now
                );
            END;
            -- Commit on success, roll back when a business rule rejected the request
            IF @StatusCode = 200
            BEGIN
                COMMIT TRANSACTION;
            END
            ELSE
            BEGIN
                ROLLBACK TRANSACTION;
            END
        END;
    END TRY
    BEGIN CATCH
        -- Capture error details first (they are lost after the next statement)
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        SET @ErrProc    = ISNULL(QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID)),
                                 ERROR_PROCEDURE());
        IF @@TRANCOUNT > 0
        BEGIN
            ROLLBACK TRANSACTION;
        END
        -- Persist the error after rollback so the log row is not undone
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
            (
                trace_id, procedure_name, error_number, error_message, error_line, created_on
            )
            VALUES
            (
                @ReferenceId, @ErrProc, @ErrNumber, @ErrMessage, @ErrLine, GETDATE()
            );
        END TRY
        BEGIN CATCH
            -- Logging must never mask the original failure; nothing more to do here
            SET @ErrNumber = @ErrNumber;
        END CATCH
        -- Internal details are never exposed to the caller; they only get the reference id
        SET @StatusCode = 500;
        SET @ErrorCode  = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField = NULL;
        SET @DataJson   = NULL;
        SET @Message    = N'An unexpected error occurred. Please contact support with the reference id.';
    END CATCH;
    ---------------------------------------------------------------------------
    -- 11. Build the JSON response (single exit point for success and failure)
    ---------------------------------------------------------------------------
    IF @StatusCode <> 200
    BEGIN
        SET @DataJson = NULL;
        SET @ErrorJson =
        (
            SELECT @ErrorCode  AS code,
                   @ErrorField AS field
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END;
    SET @MetaJson =
    (
        SELECT CAST(@ReferenceId AS VARCHAR(36))                         AS referenceId,
               CONVERT(VARCHAR(30), SYSUTCDATETIME(), 126) + 'Z'         AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    SELECT
    (
        SELECT CAST(CASE WHEN @StatusCode = 200 THEN 1 ELSE 0 END AS BIT) AS success,
               @StatusCode                                                AS statusCode,
               @Message                                                   AS [message],
               JSON_QUERY(@DataJson)                                      AS [data],
               JSON_QUERY(@ErrorJson)                                     AS error,
               JSON_QUERY(@MetaJson)                                      AS meta
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    ) AS response;
END;
GO
