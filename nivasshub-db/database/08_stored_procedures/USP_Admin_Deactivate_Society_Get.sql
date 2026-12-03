/****** Object:  StoredProcedure [dbo].[USP_Admin_Deactivate_Society_Get]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 17-Nov-2026
-- Modified:    Venkata Ramana - 17-Nov-2026
-- Modified:
-- Description: Returns the list of active societies that an admin can pick from
--              on the "Deactivate Society" screen. A super admin sees every
--              active society; any other admin sees only the society they are
--              mapped to. Every successful read is written to the admin audit log.
--              Flow:
--                1. Trim / normalise inputs
--                2. Required-field validation                   (400)
--                3. IP address validation                       (422)
--                4. Admin session validation                    (401 / 403)
--                5. Authorisation (role permission check)       (403)
--                6. Resolve the society scope                   (403)
--                7. Fetch the society list
--                8. Audit log entry (single transaction)
--                9. Build the JSON response                     (200)
--              Any unexpected error is rolled back, written to dbo.Niv_Error_Log
--              (with a trace id) and returned as a generic 500 response.
--
-- Parameters:
--   @session_token  VARCHAR(512)  Encrypted admin session token.
--   @ipadd          VARCHAR(100)  Client IP address (IPv4 or IPv6 text form, max 45 characters).
--   @dinfo          VARCHAR(100)  Client device information (stored as the audit user agent).
--
-- Returns:     One result set, one row, two columns:
--                http_status  INT            HTTP status code the API layer should send.
--                response     NVARCHAR(MAX)  JSON body (envelope below).
--
--              Envelope (success - 200):
--              {
--                "success": true,
--                "status": 200,
--                "message": "Societies fetched successfully.",
--                "data": {
--                  "totalRecords": 2,
--                  "societies": [
--                    { "societyId": 14, "societyName": "Green Meadows" },
--                    { "societyId": 9,  "societyName": "Lake View" }
--                  ]
--                },
--                "error": null,
--                "meta": { "traceId": "<guid>", "timestamp": "2026-11-17T12:06:32.123Z" }
--              }
--
--              Envelope (failure - 4xx / 500):
--              {
--                "success": false,
--                "status": 403,
--                "message": "You are not allowed to perform this operation.",
--                "data": null,
--                "error": { "code": "FORBIDDEN", "field": null },
--                "meta": { "traceId": "<guid>", "timestamp": "..." }
--              }
--
-- HTTP status / error code map:
--   200  (none)                          Societies fetched (an empty list is still 200)
--   400  VALIDATION_ERROR                Required input missing
--   401  UNAUTHORIZED                    Session invalid / expired
--   403  FORBIDDEN                       Session valid but role not permitted
--   403  ADMIN_NOT_MAPPED                Admin is not mapped to an active society
--   422  INVALID_IP_ADDRESS              IP address is malformed
--   500  INTERNAL_ERROR                  Unexpected failure (details in dbo.Niv_Error_Log by traceId)
--
-- Change log:
--   Date         By               Description
--   -----------  ---------------  ------------------------------------------------------
--   17-Nov-2026  Venkata Ramana   Reviewed and rewritten.
--                                 * BUG: Step 5 built a plain JSON array but then read
--                                   $.statusCode / $.data / $.totalRecords from it, so the
--                                   status code was always NULL and every call ended in
--                                   THROW 50002 (HTTP 500). The envelope parsing was removed;
--                                   the list is used directly and the count is derived from it.
--                                 * BUG: super admin never saw any society. @SocietyId stays
--                                   NULL for the super admin and "soc_id = @SocietyId" is never
--                                   true for NULL. Now: (@IsSuperAdmin = 1 OR soc_id = @SocietyId).
--                                 * BUG: @TotalRecords was never populated (always 0), so the
--                                   message always said "No KYC documents found." Now counted.
--                                 * BUG: module name, entity type and messages were copied from
--                                   the Staff KYC procedure ("Staff KYC Documents",
--                                   "KYC_DOCUMENT"). Audit rows are now written as module
--                                   "Society Deactivation" / entity "SOCIETY".
--                                 * BUG: an unqualified "soc_id <> 1" was mixed with an aliased
--                                   column; all columns are now alias-qualified.
--                                 * BUG: session function error codes were passed straight
--                                   through as HTTP status codes; they are now mapped to 401 / 403.
--                                 * BUG: a NULL @AdminId with a 200 session code was not
--                                   handled; it now fails with 401.
--                                 * Added IP address format / length validation (422). The audit
--                                   column is VARCHAR(45); LEFT() used to truncate silently.
--                                 * Added SET XACT_ABORT ON; CATCH captures error details first,
--                                   rolls back, then logs to dbo.Niv_Error_Log.
--                                 * Response envelope aligned with USP_Guard_Clockin_Web:
--                                   success / status / message / data / error{code, field} /
--                                   meta{traceId, timestamp}. "statusCode" is now "status",
--                                   "documents" is now "societies" and error "description"
--                                   is now "field". The result set now also returns http_status.
--                                 * Timestamp is now UTC ISO-8601 ("...Z"); it used local time
--                                   without an offset.
--                                 * CREATE OR ALTER with dbo. schema qualification; all
--                                   objects schema-qualified; indentation standardised.
--                                 * Spelling corrected in comments / messages.
--
-- Notes on normalisation (BCNF) - schema items to review (not changed here):
--   * The super admin id (21) is hard coded. Store it as a flag / role on
--     Niv_Admin_Users (or a configuration table) instead of a magic number.
--   * The passphrase is hard coded; move it to a secure configuration store.
--   * Niv_Society_Registrations.society_name is stored encrypted, so it cannot be
--     searched or sorted in SQL; consider a separate searchable name column.
--   * Society 1 is excluded as before (assumed to be the platform record). Model
--     this with a column (for example is_system) instead of a magic number.
--   * Permission ids 93-96 are hard coded; resolve them by permission code.
--   * Niv_Admin_Audit_Logs.user_agent is the deprecated TEXT type; prefer
--     VARCHAR(MAX). Audit society_id is NULL for super admin by design.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Admin_Deactivate_Society_Get]
    @session_token  VARCHAR(512),
    @ipadd          VARCHAR(100),
    @dinfo          VARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;   -- Any run-time error dooms the transaction; CATCH rolls it back.
    ---------------------------------------------------------------------------
    -- Configuration
    ---------------------------------------------------------------------------
    DECLARE @SuperAdminId  BIGINT       = 21;                          -- TODO: replace magic number with a flag / role
    DECLARE @PassPhrase    VARCHAR(100) = 'KTS';                       -- TODO: move to secure storage
    DECLARE @ModuleName    VARCHAR(100) = 'Society Deactivation';
    DECLARE @EntityType    VARCHAR(50)  = 'SOCIETY';
    DECLARE @AuditAction   VARCHAR(50)  = 'VIEW';
    ---------------------------------------------------------------------------
    -- Response / tracing
    -- @HttpStatus = NULL means "no outcome yet". Every step runs only while it
    -- is still NULL, so the first failure is the one returned.
    ---------------------------------------------------------------------------
    DECLARE @TraceId       UNIQUEIDENTIFIER = NEWID();
    DECLARE @ProcName      NVARCHAR(400)    = QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    DECLARE @HttpStatus    INT              = NULL;
    DECLARE @ErrorCode     VARCHAR(50)      = NULL;    -- Machine-readable error identifier
    DECLARE @ErrorField    VARCHAR(50)      = NULL;    -- Offending input, when applicable
    DECLARE @Message       NVARCHAR(500)    = NULL;    -- Human-readable message
    DECLARE @TotalRecords  INT              = 0;
    DECLARE @Societies     NVARCHAR(MAX)    = NULL;    -- JSON array of societies
    DECLARE @DataJson      NVARCHAR(MAX)    = NULL;
    DECLARE @ErrorJson     NVARCHAR(MAX)    = NULL;
    DECLARE @MetaJson      NVARCHAR(MAX)    = NULL;
    DECLARE @ResponseJson  NVARCHAR(MAX)    = NULL;
    ---------------------------------------------------------------------------
    -- Time (captured once so every step sees the same moment)
    ---------------------------------------------------------------------------
    DECLARE @Now           DATETIME         = GETDATE();
    ---------------------------------------------------------------------------
    -- Session / admin details
    ---------------------------------------------------------------------------
    DECLARE @AdminId       BIGINT           = NULL;
    DECLARE @RoleId        BIGINT           = NULL;
    DECLARE @SocietyId     BIGINT           = NULL;    -- NULL for the super admin (all societies)
    DECLARE @IsSuperAdmin  BIT              = 0;
    DECLARE @FnErrorCode   INT              = NULL;
    DECLARE @FnErrorMsg    VARCHAR(500)     = NULL;
    DECLARE @AuditJson     NVARCHAR(MAX)    = NULL;
    ---------------------------------------------------------------------------
    -- Error capture (used by the CATCH block)
    ---------------------------------------------------------------------------
    DECLARE @ErrNumber     INT              = NULL;
    DECLARE @ErrMessage    NVARCHAR(4000)   = NULL;
    DECLARE @ErrLine       INT              = NULL;
    ---------------------------------------------------------------------------
    -- Permissions that allow viewing the screen (role needs ANY ONE)
    -- NOTE: ids 93-96 were copied from the Staff KYC procedure - confirm they
    -- are the correct permissions for the Society Deactivation screen.
    ---------------------------------------------------------------------------
    DECLARE @RequiredPermission TABLE
    (
        permission_id BIGINT NOT NULL PRIMARY KEY
    );
    INSERT INTO @RequiredPermission (permission_id)
    VALUES (93), (94), (95), (96);
    BEGIN TRY
        -----------------------------------------------------------------------
        -- Step 1: Trim / normalise inputs
        -----------------------------------------------------------------------
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd,         '')));
        SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo,         '')));
        -----------------------------------------------------------------------
        -- Step 2: Required-field validation (400 Bad Request)
        -----------------------------------------------------------------------
        IF @session_token = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'session_token';
            SET @Message    = N'Session token is required.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'ipadd';
            SET @Message    = N'IP address is required.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'dinfo';
            SET @Message    = N'Device information is required.';
        END
        -----------------------------------------------------------------------
        -- Step 3: IP address validation (422 Unprocessable Entity)
        -- Basic check only: at most 45 characters (longest textual IPv6), hex
        -- digits / dots / colons only, and at least one "." or ":".
        -- For strict IPv4 / IPv6 parsing see USP_Guard_Clockin_Web.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            IF LEN(@ipadd) > 45
               OR @ipadd LIKE '%[^0-9A-Fa-f:.]%'
               OR (@ipadd NOT LIKE '%.%' AND @ipadd NOT LIKE '%:%')
            BEGIN
                SET @HttpStatus = 422;
                SET @ErrorCode  = 'INVALID_IP_ADDRESS';
                SET @ErrorField = 'ipadd';
                SET @Message    = N'Invalid IP address.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 4: Admin session validation (401 Unauthorized / 403 Forbidden)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT TOP (1)
                   @AdminId     = v.AdminUserId,
                   @RoleId      = v.RoleId,
                   @FnErrorCode = v.ErrorCode,
                   @FnErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @Now) AS v;
            IF ISNULL(@FnErrorCode, 0) <> 200 OR @AdminId IS NULL
            BEGIN
                SET @HttpStatus = CASE WHEN @FnErrorCode = 403 THEN 403 ELSE 401 END;
                SET @ErrorCode  = CASE WHEN @HttpStatus  = 403 THEN 'FORBIDDEN' ELSE 'UNAUTHORIZED' END;
                SET @ErrorField = 'session_token';
                SET @Message    = ISNULL(@FnErrorMsg, N'Invalid or expired session.');
            END
            ELSE IF @AdminId = @SuperAdminId
            BEGIN
                SET @IsSuperAdmin = 1;
            END
        END
        -----------------------------------------------------------------------
        -- Step 5: Authorisation - the role needs any one of the required permissions (403)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            IF NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Role_Permissions AS rp
                           INNER JOIN @RequiredPermission  AS rq
                                   ON rq.permission_id = rp.permission_id
                           WHERE  rp.role_id = @RoleId)
            BEGIN
                SET @HttpStatus = 403;
                SET @ErrorCode  = 'FORBIDDEN';
                SET @Message    = N'You are not allowed to perform this operation.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 6: Resolve the society scope (403)
        -- Super admin: @SocietyId stays NULL = all societies.
        -- Any other admin: limited to the society they are mapped to.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL AND @IsSuperAdmin = 0
        BEGIN
            SELECT @SocietyId = au.society_id
            FROM   dbo.Niv_Admin_Users AS au
            WHERE  au.admin_user_id = @AdminId
              AND  au.is_active     = 'A';
            IF @SocietyId IS NULL
            BEGIN
                SET @HttpStatus = 403;
                SET @ErrorCode  = 'ADMIN_NOT_MAPPED';
                SET @Message    = N'Admin is not mapped to any society.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 7: Fetch the society list
        -- Society 1 is excluded as in the original (assumed platform record).
        -- society_name is stored encrypted and is decrypted here only.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SET @Societies = (
                SELECT sr.soc_id AS societyId,
                       CONVERT(VARCHAR(500),
                               DECRYPTBYPASSPHRASE(@PassPhrase, sr.society_name)) AS societyName,
                        case when sr.isactive = 'A' then 'Active' when sr.isactive = 'N' then 'In - Active' end as Society_Status
                FROM   dbo.Niv_Society_Registrations AS sr
                WHERE  sr.isactive in ('A', 'N') 
                  AND  sr.soc_id  <> 1
                  AND  (@IsSuperAdmin = 1 OR sr.soc_id = @SocietyId)
                ORDER BY sr.soc_id DESC
                FOR JSON PATH, INCLUDE_NULL_VALUES
            );
            -- FOR JSON returns NULL when there are no rows.
            SET @Societies    = ISNULL(@Societies, N'[]');
            SET @TotalRecords = (SELECT COUNT(*) FROM OPENJSON(@Societies));
        END
        -----------------------------------------------------------------------
        -- Step 8: Audit log (only when data was retrieved successfully; single transaction)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SET @AuditJson = (
                SELECT @TotalRecords AS totalRecords,
                       CASE WHEN @IsSuperAdmin = 1 THEN 'ALL_SOCIETIES' ELSE 'SINGLE_SOCIETY' END AS scope
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            );
            BEGIN TRANSACTION;
            INSERT INTO dbo.Niv_Admin_Audit_Logs
                   (admin_user_id, society_id, action, module_name, entity_type,
                    entity_id, old_value_json, new_value_json,
                    ip_address, user_agent, created_at)
            VALUES (@AdminId, @SocietyId, @AuditAction, @ModuleName, @EntityType,
                    NULL, NULL, @AuditJson,
                    @ipadd, @dinfo, @Now);
            COMMIT TRANSACTION;
            SET @HttpStatus = 200;
            SET @Message    = CASE WHEN @TotalRecords = 0
                                   THEN N'No societies found.'
                                   ELSE N'Societies fetched successfully.'
                              END;
            SET @DataJson = (
                SELECT @TotalRecords          AS totalRecords,
                       JSON_QUERY(@Societies) AS societies
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            );
        END
    END TRY
    BEGIN CATCH
        -----------------------------------------------------------------------
        -- Unexpected error: capture details first, then roll back, then log.
        -----------------------------------------------------------------------
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        -- XACT_STATE() = -1 means the transaction is doomed and can only be rolled back.
        IF XACT_STATE() <> 0
        BEGIN
            ROLLBACK TRANSACTION;
        END
        -- Log after the rollback so the log row survives. A failure while logging
        -- must never hide the original error from the caller.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@TraceId, @ProcName, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Intentionally empty: logging is best effort.
            SET @ErrNumber = @ErrNumber;
        END CATCH
        SET @HttpStatus   = 500;
        SET @ErrorCode    = 'INTERNAL_ERROR';
        SET @ErrorField   = NULL;
        SET @DataJson     = NULL;
        SET @TotalRecords = 0;
        -- Internal SQL error text is never returned to the client; use the traceId to find it in the log.
        SET @Message      = N'An unexpected error occurred. Please try again or contact support with the trace id.';
    END CATCH
    ---------------------------------------------------------------------------
    -- Build the JSON response (always reached, success or failure)
    ---------------------------------------------------------------------------
    IF @HttpStatus IS NULL
    BEGIN
        -- Safety net: no step set an outcome, which should never happen.
        SET @HttpStatus = 500;
        SET @ErrorCode  = 'INTERNAL_ERROR';
        SET @Message    = N'An unexpected error occurred. Please try again or contact support with the trace id.';
    END
    IF @HttpStatus >= 400
    BEGIN
        SET @ErrorJson = (
            SELECT @ErrorCode  AS code,
                   @ErrorField AS field
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    SET @MetaJson = (
        SELECT @TraceId AS traceId,
               CONVERT(VARCHAR(23), SYSUTCDATETIME(), 126) + 'Z' AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    SET @ResponseJson = (
        SELECT CASE WHEN @HttpStatus BETWEEN 200 AND 299 THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS success,
               @HttpStatus              AS [status],
               @Message                 AS [message],
               JSON_QUERY(@DataJson)    AS [data],
               JSON_QUERY(@ErrorJson)   AS [error],
               JSON_QUERY(@MetaJson)    AS [meta]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @HttpStatus   AS http_status,
           @ResponseJson AS response;
END
GO
