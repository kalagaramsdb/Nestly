/****** Object:  StoredProcedure [dbo].[USP_Admin_Add_Gate]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Modified:    30-Oct-2026 - Gate location now supplied as @gateloclat / @gateloclong
--                            and stored in Niv_Gate_Details.location as JSON.
-- Modified:    31-Oct-2026 - Society id 1 is blocked from adding gates (403).
-- Description: Adds a new gate for a society.
--
-- Parameters:
--     @session_token  Admin session token (required).
--     @socid          Society id. Mandatory for super admin; ignored for society admins.
--                     Society id 1 is not permitted to add gates (returns 403).
--     @gate_name      Gate name (required, unique per active society gate).
--     @gatetype       Gate type, e.g. Entry / Exit / Service (required).
--     @gateloclat     Gate latitude  (required, -90  to 90).
--     @gateloclong    Gate longitude (required, -180 to 180).
--     @ipadd          Caller IP address (required, for audit).
--     @dinfo          Caller device information (required, for audit).
--
-- Stored in Niv_Gate_Details.location:
--     {"lat":17.385044,"long":78.486671}
--
-- Returns one JSON object.
--     Success (201):
--       {
--         "success": true,
--         "statusCode": 201,
--         "message": "Gate created successfully.",
--         "data": { "gateId": 10, "societyId": 5, "gateName": "Main Gate",
--                   "gateType": "Entry",
--                   "gateLocation": { "lat": 17.385044, "long": 78.486671 },
--                   "status": "A" },
--         "error": null,
--         "referenceId": "<GUID>",
--         "timestamp": "2026-10-30T10:15:30.123Z"
--       }
--     Failure (400 / 401 / 403 / 409 / 500):
--       {
--         "success": false,
--         "statusCode": 400,
--         "message": "Gate name is required.",
--         "data": null,
--         "error": { "code": "VALIDATION_ERROR", "field": "gate_name" },
--         "referenceId": "<GUID>",
--         "timestamp": "2026-10-30T10:15:30.123Z"
--       }
-- =============================================
CREATE PROCEDURE [dbo].[USP_Admin_Add_Gate]
(
    @session_token VARCHAR(MAX),
    @socid         BIGINT = 0,
    @gate_name     VARCHAR(100),
    @gatetype      VARCHAR(100),
    @gateloclat    VARCHAR(100),
    @gateloclong   VARCHAR(100),
    @ipadd         VARCHAR(500),
    @dinfo         VARCHAR(500)
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    ---------------------------------------------------------------------------
    -- 1. Variable declarations
    ---------------------------------------------------------------------------
    DECLARE @StatusCode  INT              = 200;
    DECLARE @ErrorCode   VARCHAR(50)      = NULL;
    DECLARE @ErrorField  VARCHAR(100)     = NULL;
    DECLARE @Message     NVARCHAR(2048)   = N'';
    DECLARE @ReferenceId UNIQUEIDENTIFIER = NEWID();
    DECLARE @Now         DATETIME         = GETDATE();
    DECLARE @PassPhrase   VARCHAR(100) = 'KTS';  -- NOTE: move out of code when possible
    DECLARE @SuperAdminId BIGINT       = 21;
    DECLARE @BlockedSocId BIGINT       = 1;      -- society not allowed to add gates
    DECLARE @RoleId      BIGINT       = NULL;
    DECLARE @AdminId     BIGINT       = NULL;
    DECLARE @FnErrorCode INT          = NULL;
    DECLARE @FnErrorMsg  VARCHAR(500) = NULL;
    DECLARE @ResolvedSocId BIGINT = NULL;
    DECLARE @NewGateId     BIGINT = NULL;
    -- Gate location (lat/long stored together as JSON)
    DECLARE @Lat         DECIMAL(9,6)  = NULL;
    DECLARE @Lng         DECIMAL(9,6)  = NULL;
    DECLARE @GateLocJson NVARCHAR(200) = NULL;
    DECLARE @DataJson  NVARCHAR(MAX) = NULL;
    DECLARE @ErrorJson NVARCHAR(MAX) = NULL;
    DECLARE @ErrNumber  INT            = NULL;
    DECLARE @ErrMessage NVARCHAR(4000) = NULL;
    DECLARE @ErrLine    INT            = NULL;
    DECLARE @ErrProc    NVARCHAR(200)  = NULL;
    BEGIN TRY
        ---------------------------------------------------------------------------
        -- 2. Sanitise input
        ---------------------------------------------------------------------------
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        SET @socid         = ISNULL(@socid, 0);
        SET @gate_name     = LTRIM(RTRIM(ISNULL(@gate_name, '')));
        SET @gatetype      = LTRIM(RTRIM(ISNULL(@gatetype, '')));
        SET @gateloclat    = LTRIM(RTRIM(ISNULL(@gateloclat, '')));
        SET @gateloclong   = LTRIM(RTRIM(ISNULL(@gateloclong, '')));
        ---------------------------------------------------------------------------
        -- 3. Input validation (400) - first failure wins
        ---------------------------------------------------------------------------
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
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'device_info';
            SET @Message    = N'Device information is required.';
        END
        ELSE IF @gate_name = ''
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
            SET @Lat = TRY_CAST(@gateloclat  AS DECIMAL(9,6));
            SET @Lng = TRY_CAST(@gateloclong AS DECIMAL(9,6));
            IF @Lat IS NULL OR @Lat NOT BETWEEN -90 AND 90
            BEGIN
                SET @StatusCode = 400;
                SET @ErrorCode  = 'VALIDATION_ERROR';
                SET @ErrorField = 'gate_location_lat';
                SET @Message    = N'Latitude must be a number between -90 and 90.';
            END
            ELSE IF @Lng IS NULL OR @Lng NOT BETWEEN -180 AND 180
            BEGIN
                SET @StatusCode = 400;
                SET @ErrorCode  = 'VALIDATION_ERROR';
                SET @ErrorField = 'gate_location_long';
                SET @Message    = N'Longitude must be a number between -180 and 180.';
            END
            ELSE
            BEGIN
                -- Result: {"lat":17.385044,"long":78.486671}
                SET @GateLocJson = (SELECT @Lat AS lat, @Lng AS [long]
                                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
            END
        END
        ---------------------------------------------------------------------------
        -- 4. Session validation (401 / 403)
        ---------------------------------------------------------------------------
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
        END
        ---------------------------------------------------------------------------
        -- 5. Resolve the society
        ---------------------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            IF @AdminId = @SuperAdminId
            BEGIN
                IF @socid = 0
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
        END
        ---------------------------------------------------------------------------
        -- 5b. Society restriction (403)
        --     Checked on the resolved society, so it applies to both the super
        --     admin (@socid = 1) and a society admin mapped to society 1.
        ---------------------------------------------------------------------------
        IF @StatusCode = 200 AND @ResolvedSocId = @BlockedSocId
        BEGIN
            SET @StatusCode = 403;
            SET @ErrorCode  = 'FORBIDDEN';
            SET @ErrorField = 'society_id';
            SET @Message    = N'Adding gates is not allowed for this society.';
        END
        ---------------------------------------------------------------------------
        -- 6. Permission check (403)
        ---------------------------------------------------------------------------
        IF  @StatusCode = 200
        AND NOT EXISTS (SELECT 1
                        FROM   dbo.Niv_Role_Permissions AS rp
                        WHERE  rp.role_id       = @RoleId
                          AND  rp.permission_id IN (3, 23, 43, 63))
        BEGIN
            SET @StatusCode = 403;
            SET @ErrorCode  = 'FORBIDDEN';
            SET @Message    = N'You are not allowed to perform this operation.';
        END
        ---------------------------------------------------------------------------
        -- 7. Duplicate check + insert in ONE transaction (409 on duplicate)
        ---------------------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            BEGIN TRANSACTION;
            IF EXISTS (SELECT 1
                       FROM   dbo.Niv_Gate_Details WITH (UPDLOCK, HOLDLOCK)
                       WHERE  soc_id    = @ResolvedSocId
                         AND  status    = 'A'
                         AND  gate_name = @gate_name)
            BEGIN
                SET @StatusCode = 409;
                SET @ErrorCode  = 'DUPLICATE_GATE_NAME';
                SET @ErrorField = 'gate_name';
                SET @Message    = N'A gate with the same name is already registered in this society.';
            END
            ELSE IF EXISTS (SELECT 1
                            FROM   dbo.Niv_Gate_Details WITH (UPDLOCK, HOLDLOCK)
                            WHERE  soc_id    = @ResolvedSocId
                              AND  status    = 'A'
                              AND  gate_type = @gatetype
                              AND  location  = @GateLocJson)
            BEGIN
                SET @StatusCode = 409;
                SET @ErrorCode  = 'DUPLICATE_GATE_LOCATION';
                SET @ErrorField = 'gate_location';
                SET @Message    = N'A gate of the same type is already registered at this location in this society.';
            END
            IF @StatusCode = 200
            BEGIN
                INSERT INTO dbo.Niv_Gate_Details (soc_id, gate_name, gate_type, location, status)
                VALUES (@ResolvedSocId, @gate_name, @gatetype, @GateLocJson, 'A');
                SET @NewGateId = SCOPE_IDENTITY();
                SET @DataJson = (SELECT @NewGateId               AS gateId,
                                        @ResolvedSocId           AS societyId,
                                        @gate_name               AS gateName,
                                        @gatetype                AS gateType,
                                        JSON_QUERY(@GateLocJson) AS gateLocation,   -- nested object, not an escaped string
                                        'A'                      AS [status]
                                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
                -- Audit trail, same transaction as the insert
                INSERT INTO dbo.Niv_Admin_Audit_Logs
                       (admin_user_id, society_id, action, module_name, entity_type,
                        entity_id, old_value_json, new_value_json, ip_address, user_agent, created_at)
                VALUES (@AdminId, @ResolvedSocId, 'CREATE', 'Gate Management', 'Niv_Gate_Details',
                        @NewGateId, NULL, @DataJson, LEFT(@ipadd, 45), @dinfo, @Now);
                COMMIT TRANSACTION;
                SET @StatusCode = 201;
                SET @Message    = N'Gate created successfully.';
            END
            ELSE
            BEGIN
                ROLLBACK TRANSACTION;
            END
        END
    END TRY
    BEGIN CATCH
        ---------------------------------------------------------------------------
        -- 8. Unexpected errors (500)
        ---------------------------------------------------------------------------
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        SET @ErrProc    = ISNULL(ERROR_PROCEDURE(), OBJECT_NAME(@@PROCID));
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@ReferenceId, LEFT(@ErrProc, 200), @ErrNumber, LEFT(@ErrMessage, 4000), @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Intentionally empty: logging is best-effort.
        END CATCH
        IF @ErrNumber IN (2601, 2627)
        BEGIN
            SET @StatusCode = 409;
            SET @ErrorCode  = 'DUPLICATE_GATE_NAME';
            SET @ErrorField = 'gate_name';
            SET @Message    = N'A gate with the same name is already registered in this society.';
        END
        ELSE
        BEGIN
            SET @StatusCode = 500;
            SET @ErrorCode  = 'INTERNAL_ERROR';
            SET @ErrorField = NULL;
            SET @Message    = N'An unexpected error occurred. Please contact support with the reference id.';
        END
        SET @DataJson = NULL;
    END CATCH
    ---------------------------------------------------------------------------
    -- 9. Build and return the JSON response
    ---------------------------------------------------------------------------
    IF @ErrorCode IS NOT NULL
    BEGIN
        SET @ErrorJson = (SELECT @ErrorCode  AS code,
                                 @ErrorField AS field
                          FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES);
    END
    SELECT CASE WHEN @StatusCode IN (200, 201) THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS success,
           @StatusCode                                                                     AS statusCode,
           @Message                                                                        AS [message],
           JSON_QUERY(@DataJson)                                                           AS [data],
           JSON_QUERY(@ErrorJson)                                                          AS [error],
           @ReferenceId                                                                    AS referenceId,
           CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z'                               AS [timestamp]
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES;
END
GO
