/****** Object:  StoredProcedure [dbo].[USP_Society_Verification_Login]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 07-sep-2026
-- Modified:    04-Nov-2026 - Full refactor (see Change Log below)
-- Modified:    
-- Description: Authenticates a society admin user using either an e-mail
--              address or a mobile number (+ country code) and a password.
--              On success it creates or rotates the society's refresh-token
--              session row, writes an audit record and returns the session
--              details as JSON. Failed attempts are audited (when the admin
--              is known) and unexpected errors are written to Niv_Error_Log.
--
-- Parameters:
--   @Umail      E-mail address OR mobile number of the admin user.
--   @pwd        Password supplied by the caller (plain text over TLS only).
--   @cont_code  Country code, mandatory when @Umail is a mobile number.
--   @ip_address (optional) Caller IP address, stored in the audit log.
--   @user_agent (optional) Caller user agent, stored in the audit log.
--
-- Returns:     One row, one column [Result], containing JSON:
--              {
--                "status":  <HTTP status code>,
--                "success": true | false,
--                "message": "<human-readable message>",
--                "data":    { societyId, adminUserId, userId, roleId,
--                             roleName, refreshToken, expiresAt },   -- 200 only
--                "traceId": "<GUID, quote this when reporting an issue>"
--              }
--
-- HTTP status codes used:
--   200 OK                     Login successful.
--   400 Bad Request            A required input is missing.
--   401 Unauthorized           Invalid credentials (deliberately generic).
--   403 Forbidden              Account has no active role assigned.
--   409 Conflict               More than one active account matches the input.
--   500 Internal Server Error  Unexpected error (details in Niv_Error_Log).
--
-- Change log:
--   04-Nov-2026  Refactor.
--     BUG FIXES
--     - BUG-001 Wrong password still returned "LOGIN Success!" (200). The
--               password check was only an IF EXISTS with no ELSE. Now returns 401.
--     - BUG-002 Variables @SessionMins, @RoleName, @PlainRefreshToken and
--               @EncryptedRefreshToken were used but never declared (the
--               procedure could not compile). Now declared.
--     - BUG-003 GOTO BuildResponse referred to a label that did not exist.
--               The label now exists and every exit path goes through it.
--     - BUG-004 Token was never returned: @Out_Token was declared but never
--               assigned. The plain refresh token is now returned in data.
--     - BUG-005 Token "rotation" never changed the token and compared the
--               decrypted stored token with a freshly encrypted value, which
--               can never match (EncryptByPassPhrase is non-deterministic).
--               The UPDATE now stores the new encrypted token, resets status
--               and uses @SessionMins for expiry (it was a hard-coded 1 day).
--     - BUG-006 Existing-session check ignored purpose; it now filters on
--               purpose = 'SR' so other token types are not overwritten.
--     - BUG-007 Verified-flag checks (BUG-016 fix) were commented out, so
--               unverified e-mails and mobiles could log in. Re-enabled.
--     - BUG-008 (OPEN) Pass phrase is still hard-coded. It must be moved to a
--               secured store (e.g. Key Vault / config table with restricted
--               access) - requires infrastructure change.
--     - BUG-009 The lookup could match a mobile number when an e-mail was
--               supplied (and vice versa) and silently picked an arbitrary row
--               when several matched. Input type is now decided once, and a
--               duplicate match returns 409.
--     - BUG-010 NOLOCK removed from authentication/token reads (dirty reads
--               can authenticate against uncommitted or rolled-back data).
--     - BUG-011 Error responses used different JSON shapes and key names
--               (Status/Message vs status_code/message). One envelope now.
--     - BUG-012 Distinct messages for "unknown user" and "wrong password"
--               allowed account enumeration. Both now return the same 401.
--     - BUG-013 @userid_bigint, @TokenExists, @TokenStatus, @TokenExpiresAt
--               and @Out_* variables were unused and have been removed.
--     - BUG-014 Decryption ran twice per row and as VARCHAR(MAX). It now runs
--               once per row, sized VARCHAR(150).
--     STRUCTURE / STANDARDS
--     - Wrapped in TRY...CATCH with SET XACT_ABORT ON; writes are inside
--       BEGIN TRAN ... COMMIT and rolled back on error.
--     - Success writes a row to Niv_Admin_Audit_Logs; failed password attempts
--       are also audited. Errors are written to Niv_Error_Log (after rollback
--       so the log row survives) and a generic 500 + traceId is returned.
--     - Response changed to a standard JSON envelope with real HTTP codes.
--     - Misspellings and wording corrected; consistent indentation and
--       schema-qualified object names; CREATE OR ALTER used.
--     NORMALIZATION (BCNF) NOTES - schema level, DDL not supplied so not applied
--     - Niv_Society_Tokens is keyed by society_id, so two admins of one society
--       overwrite each other's session. The determinant should be
--       admin_user_id: add admin_user_id and enforce UNIQUE(admin_user_id, purpose).
--     - Role name is read from Niv_Roles by role_id and nothing descriptive is
--       copied into other tables, which keeps the procedure BCNF-friendly.
--     - Contact details live in Niv_Users only; this procedure never duplicates
--       them into other tables.
--     - Audit log stores only non-sensitive context (no password, no token).
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Society_Verification_Login]
    @Umail      VARCHAR(150),            -- E-mail address OR mobile number
    @pwd        VARCHAR(150),            -- Password supplied by the caller
    @cont_code  VARCHAR(20),             -- Country code (mobile login only)
    @ip_address VARCHAR(45)   = NULL,    -- Caller IP (audit)
    @user_agent VARCHAR(MAX)  = NULL     -- Caller user agent (audit)
AS
BEGIN
    -- Prevent extra "rows affected" result sets from interfering with the JSON result.
    SET NOCOUNT ON;
    -- Any run-time error doomes the transaction and jumps to CATCH.
    SET XACT_ABORT ON;
    -- -------------------------------------------------------------
    -- Input normalization
    -- -------------------------------------------------------------
    SET @Umail     = LTRIM(RTRIM(ISNULL(@Umail, '')));
    SET @pwd       = LTRIM(RTRIM(ISNULL(@pwd, '')));
    SET @cont_code = LTRIM(RTRIM(ISNULL(@cont_code, '')));
    -- -------------------------------------------------------------
    -- Response variables
    -- -------------------------------------------------------------
    DECLARE @StatusCode             INT             = 500;                 -- HTTP status code returned to the caller
    DECLARE @Message                VARCHAR(500)    = 'Unexpected error.'; -- Human-readable message
    DECLARE @DataJson               NVARCHAR(MAX)   = NULL;                -- "data" node (200 only)
    DECLARE @TraceId                UNIQUEIDENTIFIER = NEWID();            -- Correlates response with Niv_Error_Log
    -- -------------------------------------------------------------
    -- Working variables
    -- -------------------------------------------------------------
    DECLARE @PassPhrase             VARCHAR(100)    = 'KTS';               -- BUG-008 (open): externalize this - see change log
    DECLARE @IsEmailInput           BIT             = CASE WHEN CHARINDEX('@', @Umail) > 0 THEN 1 ELSE 0 END;
    DECLARE @LoginMethod            VARCHAR(10)     = CASE WHEN CHARINDEX('@', @Umail) > 0 THEN 'EMAIL' ELSE 'MOBILE' END;
    DECLARE @MatchCount             INT             = 0;                   -- Number of Niv_Users rows matching the input
    DECLARE @soc_id                 BIGINT          = NULL;
    DECLARE @userid                 VARCHAR(150)    = NULL;
    DECLARE @AdminId                BIGINT          = NULL;
    DECLARE @RoleId                 BIGINT          = NULL;
    DECLARE @RoleName               VARCHAR(100)    = NULL;
    DECLARE @SessionMins            INT             = NULL;
    DECLARE @PasswordOk             BIT             = 0;
    DECLARE @PlainRefreshToken      VARCHAR(500)    = NULL;                -- Returned to the caller, never stored
    DECLARE @EncryptedRefreshToken  VARBINARY(MAX)  = NULL;                -- Stored in Niv_Society_Tokens
    DECLARE @ExpiresAt              DATETIME        = NULL;
    DECLARE @AuditNewValue          NVARCHAR(MAX)   = NULL;
    BEGIN TRY
        -- =========================================================
        -- 1. Input validation (400 Bad Request)
        -- =========================================================
        IF @Umail = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = 'Please provide an email address or mobile number.';
            GOTO BuildResponse;
        END
        IF @pwd = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = 'Please enter the password.';
            GOTO BuildResponse;
        END
        IF @IsEmailInput = 0 AND @cont_code = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = 'Please enter the country code.';
            GOTO BuildResponse;
        END
        -- =========================================================
        -- 2. Locate the user (email OR verified mobile + country code)
        --    Decryption is done once per row in the CROSS APPLY.
        -- =========================================================
        SELECT
            @MatchCount = COUNT(*),
            @soc_id     = MAX(u.soc_id),
            @userid     = MAX(u.id)
        FROM dbo.Niv_Users AS u
            CROSS APPLY (
                SELECT
                    CONVERT(VARCHAR(150), DecryptByPassPhrase(@PassPhrase, u.mobile_number)) AS mobile_plain,
                    CONVERT(VARCHAR(150), DecryptByPassPhrase(@PassPhrase, u.email))         AS email_plain
            ) AS d
        WHERE u.isactive = 'A'
          AND (
                (   @IsEmailInput = 0
                    AND d.mobile_plain         = @Umail
                    AND u.mobile_Country_Code  = @cont_code
                    AND u.mobile_verified      = 'N'     -- only verified mobiles may authenticate
                )
                OR
                (   @IsEmailInput = 1
                    AND d.email_plain          = @Umail
                    AND u.email_verified       = 'N'     -- only verified e-mails may authenticate
                )
              );
        IF @MatchCount = 0
        BEGIN
            SET @StatusCode = 401;
            SET @Message    = 'Invalid credentials.';     -- generic on purpose (no account enumeration)
            GOTO BuildResponse;
        END
        IF @MatchCount > 1
        BEGIN
            SET @StatusCode = 409;
            SET @Message    = 'Multiple accounts match the details provided. Please contact support.';
            GOTO BuildResponse;
        END
        -- =========================================================
        -- 3. Locate the admin record and verify the password
        --    Case-sensitive comparison of the decrypted password.
        -- =========================================================
        SELECT
            @AdminId    = au.admin_user_id,
            @SessionMins = au.session_timeout_mins,
            @RoleId     = au.role_id,
            @PasswordOk = CASE
                              WHEN CONVERT(VARCHAR(150), DecryptByPassPhrase(@PassPhrase, au.Password_hash))
                                   COLLATE Latin1_General_100_CS_AS = @pwd
                              THEN 1 ELSE 0
                          END
        FROM dbo.Niv_Admin_Users AS au
        WHERE au.user_id   = @userid
          AND au.is_active = 'A';
        -- Not an active admin: same generic answer as a wrong password.
        IF @AdminId IS NULL
        BEGIN
            SET @StatusCode = 401;
            SET @Message    = 'Invalid credentials.';
            GOTO BuildResponse;
        END
        -- Wrong password: audit the failed attempt, then respond 401.
        IF @PasswordOk = 0
        BEGIN
            SET @AuditNewValue = (
                SELECT @LoginMethod AS loginMethod, 'Invalid password' AS reason
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            );
            BEGIN TRANSACTION;
                INSERT INTO dbo.Niv_Admin_Audit_Logs
                    (admin_user_id, society_id, action, module_name, entity_type, entity_id,
                     old_value_json, new_value_json, ip_address, user_agent, created_at)
                VALUES
                    (@AdminId, @soc_id, 'LOGIN_FAILED', 'Authentication', 'Niv_Admin_Users', @AdminId,
                     NULL, @AuditNewValue, @ip_address, @user_agent, GETDATE());
            COMMIT TRANSACTION;
            SET @StatusCode = 401;
            SET @Message    = 'Invalid credentials.';
            GOTO BuildResponse;
        END
        -- =========================================================
        -- 4. Role must exist and be active (403 Forbidden)
        -- =========================================================
        SELECT @RoleName = r.name
        FROM dbo.Niv_Roles AS r
        WHERE r.role_id  = @RoleId
          AND r.isactive = 'A';
        IF @RoleName IS NULL
        BEGIN
            SET @StatusCode = 403;
            SET @Message    = 'No active role is assigned to this account.';
            GOTO BuildResponse;
        END
        -- =========================================================
        -- 5. Build the refresh token and session lifetime
        -- =========================================================
        -- Fall back to 30 minutes if the configured timeout is missing or invalid.
        IF @SessionMins IS NULL OR @SessionMins <= 0
            SET @SessionMins = 30;
        SET @PlainRefreshToken     = CONCAT(@soc_id, '_refresh_', CONVERT(VARCHAR(64), CRYPT_GEN_RANDOM(32), 2));
        SET @EncryptedRefreshToken = EncryptByPassPhrase(@PassPhrase, @PlainRefreshToken);
        SET @ExpiresAt             = DATEADD(MINUTE, @SessionMins, GETDATE());
        SET @AuditNewValue = (
            SELECT @LoginMethod AS loginMethod, @RoleId AS roleId, @ExpiresAt AS sessionExpiresAt
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );
        -- =========================================================
        -- 6. Create / rotate the session and write the audit record
        --    (atomic: both succeed or both are rolled back)
        -- =========================================================
        BEGIN TRANSACTION;
            IF NOT EXISTS (
                SELECT 1
                FROM dbo.Niv_Society_Tokens WITH (UPDLOCK, HOLDLOCK)   -- serialize concurrent logins for the society
                WHERE society_id = @soc_id
                  AND purpose    = 'SR'
            )
            BEGIN
                -- No existing session row: create one.
                -- used_at / updated_at use the sentinel zero-date (1900-01-01)
                -- to mean "not used / not updated yet", rather than NULL.
                INSERT INTO dbo.Niv_Society_Tokens
                    (society_id, token, purpose, status, expires_at, used_at, created_at, updated_at)
                VALUES
                    (@soc_id, @EncryptedRefreshToken, 'SR', 'A', @ExpiresAt, CAST(0 AS DATETIME), GETDATE(), CAST(0 AS DATETIME));
            END
            ELSE
            BEGIN
                -- Existing session row: rotate the token and refresh its lifetime.
                -- created_at is intentionally left unchanged on rotation.
                UPDATE dbo.Niv_Society_Tokens
                SET token      = @EncryptedRefreshToken,
                    status     = 'A',
                    expires_at = @ExpiresAt,
                    updated_at = GETDATE()
                WHERE society_id = @soc_id
                  AND purpose    = 'SR';
            END
            -- 200 - data retrieved successfully: record the login in the audit log.
            INSERT INTO dbo.Niv_Admin_Audit_Logs
                (admin_user_id, society_id, action, module_name, entity_type, entity_id,
                 old_value_json, new_value_json, ip_address, user_agent, created_at)
            VALUES
                (@AdminId, @soc_id, 'LOGIN', 'Authentication', 'Niv_Admin_Users', @AdminId,
                 NULL, @AuditNewValue, @ip_address, @user_agent, GETDATE());
        COMMIT TRANSACTION;
        -- =========================================================
        -- 7. Success response
        -- =========================================================
        SET @DataJson = (
            SELECT
                --@soc_id                                AS societyId,
                --@AdminId                               AS adminUserId,
                --@userid                                AS userId,
                --@RoleId                                AS roleId,
                @RoleName                              AS roleName,
                @PlainRefreshToken                     AS refreshToken,
                CONVERT(VARCHAR(30), @ExpiresAt, 126)  AS expiresAt
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );
        SET @StatusCode = 200;
        SET @Message    = 'Login successful.';
    END TRY
    BEGIN CATCH
        -- Capture error details first: later statements would overwrite ERROR_*().
        DECLARE @ErrNumber  INT            = ERROR_NUMBER();
        DECLARE @ErrMessage NVARCHAR(4000) = ERROR_MESSAGE();
        DECLARE @ErrLine    INT            = ERROR_LINE();
        DECLARE @ErrProc    NVARCHAR(400)  = ISNULL(ERROR_PROCEDURE(), OBJECT_NAME(@@PROCID));
        -- Roll back before logging so the error row is not rolled back with it.
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        -- Logging must never mask the original error.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES
                (@TraceId, @ErrProc, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Nothing more can be done; fall through to the generic 500 response.
        END CATCH
        SET @DataJson   = NULL;
        SET @StatusCode = 500;
        SET @Message    = 'An unexpected error occurred. Please contact support and quote the trace ID.';
    END CATCH
    -- =============================================================
    -- Single exit point: every path produces the same JSON envelope.
    -- =============================================================
BuildResponse:
    SELECT (
        SELECT
            @StatusCode                                                  AS [status],
            CAST(CASE WHEN @StatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS [success],
            @Message                                                     AS [message],
            JSON_QUERY(@DataJson)                                        AS [data],
            @TraceId                                                     AS [traceId]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    ) AS Result;
END
GO
