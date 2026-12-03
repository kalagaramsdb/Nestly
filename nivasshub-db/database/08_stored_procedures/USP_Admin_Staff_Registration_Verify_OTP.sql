/****** Object:  StoredProcedure [dbo].[USP_Admin_Staff_Registration_Verify_OTP]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  2026-11-01
-- Modified by:  
-- Modified on:  
-- Description:  Verifies the OTP sent during admin-initiated staff registration.
--               On success the registration token is closed, the registration is
--               marked completed and an audit row is written (single transaction).
--               On any unexpected failure the error is written to Niv_Error_Log and a
--               generic 500 response with a reference id (trace_id) is returned.
--
-- Parameters:
--   @session_token  Admin session token (encrypted, validated by fn_ValidateAdminSession)
--   @ipadd          Caller IP address (max 45 chars, IPv6 safe)
--   @dinfo          Caller device / user-agent information
--   @otp            OTP entered by the user (max 10 chars)
--   @staffregtoken  Staff registration token issued when registration started
--   @identifier     Identifier the OTP was sent to (same length as OTP generate proc)
--   @otptype        OTP type (same length as OTP generate proc)
--
-- Returns:      Single JSON document (one row, one column), industry-standard envelope.
--
--   Success (200):
--     {
--       "success": true,
--       "statusCode": 200,
--       "message": "OTP verified successfully.",
--       "data": { "nextStep": "GKYCV" },
--       "timestamp": "2026-11-01T10:15:30.123Z"
--     }
--
--   Failure (4xx / 500):
--     {
--       "success": false,
--       "statusCode": 400,
--       "message": "Invalid or expired OTP.",
--       "error": { "code": "INVALID_OTP", "field": "otp" },
--       "timestamp": "2026-11-01T10:15:30.123Z"
--     }
--     (500 carries "error.referenceId" = trace_id stored in Niv_Error_Log)
--
-- HTTP status codes used:
--   200 OK                     OTP verified, registration completed
--   400 Bad Request           Missing / malformed input, invalid or expired OTP
--   401 Unauthorized          Session missing, invalid or expired
--   403 Forbidden             Role lacks the required permission
--   404 Not Found             Staff registration token not found
--   409 Conflict              Already completed, or state changed concurrently
--   410 Gone                  Registration token is closed
--   422 Unprocessable Entity  Token exists but has no vendor linked
--   500 Internal Server Error Unexpected failure (logged in Niv_Error_Log)
--
-- Change log:
--   2026-11-01  Venkata Ramana  Rewritten. Fixes:
--     1. Removed the SSMS template line "SELECT <@Param1, sysname, @p1> ..." (syntax
--        error, and no JSON was ever returned). Now returns a JSON envelope.
--     2. Added TRY/CATCH, explicit BEGIN/COMMIT/ROLLBACK TRANSACTION and
--        SET XACT_ABORT ON. Errors are logged to Niv_Error_Log (trace_id returned).
--     3. Added audit logging to Niv_Admin_Audit_Logs on success (the resolved
--        @AdminId was previously never used).
--     4. @ipadd is VARCHAR(500) but ip_address columns are VARCHAR(45): now validated
--        (400) so a long value can never cause a truncation error.
--     5. Guard token lookup: matched rows are no longer ambiguous; added a 422 check
--        when @VendorId is NULL (OTP would otherwise be verified against NULL).
--     6. Corrected misleading comment (usp_verify_otp_guard) - the proc called is
--        usp_verify_otp_staff. "Guard" wording replaced by "staff" consistently.
--     7. Corrected misspelt words and inconsistent indentation.
--     8. Replaced "CREATE PROCEDURE" with "CREATE OR ALTER" so the script is re-runnable.
--
-- Known risks / recommendations (outside this procedure's scope):
--   a. PERFORMANCE: DECRYPTBYPASSPHRASE(...) on every row of
--      NIV_Staff_Registration_Token is non-sargable (full scan). Store a SHA2_256 hash
--      of the token in an indexed column and compare on that instead.
--   b. SECURITY: the passphrase is hard-coded. Move it to a secured configuration
--      store / key vault and pass it in, or use a certificate / symmetric key.
--   c. OTP verification is intentionally OUTSIDE the transaction. Failed-attempt
--      counters written by usp_verify_otp_staff must survive a rollback.
--   d. INSERT ... EXEC cannot be nested: do not call this proc from inside another
--      INSERT ... EXEC.
--   e. user_agent is TEXT in Niv_Admin_Audit_Logs (deprecated type). Prefer
--      VARCHAR(MAX) / NVARCHAR(MAX) when the table is next altered.
--
-- BCNF / normalisation notes:
--   * Permission ids were hard-coded in the proc. They now live in one table variable
--     (@AllowedPermissions). Recommended: move to a table such as
--     dbo.Niv_Operation_Permissions (operation_code, permission_id) so the mapping is
--     data, not code:
--         CREATE TABLE dbo.Niv_Operation_Permissions
--         (   operation_code VARCHAR(100) NOT NULL,
--             permission_id  INT          NOT NULL,
--             CONSTRAINT PK_Niv_Operation_Permissions
--                 PRIMARY KEY (operation_code, permission_id)   );
--   * NIV_Staff_Registration_Token mixes registration state (current_step,
--     is_registration_completed, isactive) with request context (ip_address,
--     user_agent). Request context depends on the event, not on session_ID, so it is
--     recorded in Niv_Admin_Audit_Logs here (the correct place). Consider dropping
--     those two columns from the token table.
--   * is_registration_completed and isactive overlap (completed => inactive). Keep
--     one status column, or add a CHECK constraint, to avoid update anomalies.
--   * Audit old/new values are stored as JSON per the audit table's design.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Admin_Staff_Registration_Verify_OTP]
    @session_token  VARCHAR(512),
    @ipadd          VARCHAR(500),
    @dinfo          VARCHAR(500),
    @otp            VARCHAR(10),
    @staffregtoken  VARCHAR(MAX),
    @identifier     VARCHAR(500),   -- Must match the length used in the OTP generate procedure
    @otptype        VARCHAR(50)     -- Must match the length used in the OTP generate procedure
AS
BEGIN
    -- Prevent extra "rows affected" messages from interfering with the JSON result
    SET NOCOUNT ON;
    -- Any run-time error dooms the transaction and jumps to CATCH
    SET XACT_ABORT ON;
    /* ------------------------------------------------------------------
       Response variables
       ------------------------------------------------------------------ */
    DECLARE @StatusCode         INT            = 200;              -- HTTP status code
    DECLARE @ErrorCode          VARCHAR(50)    = NULL;             -- Machine-readable error code
    DECLARE @ErrorField         VARCHAR(100)   = NULL;             -- Offending field (if any)
    DECLARE @Message            NVARCHAR(2048) = N'Success';       -- Human-readable message
    DECLARE @ReferenceId        VARCHAR(36)    = NULL;             -- Error reference (500 only)
    DECLARE @NextStep           VARCHAR(20)    = NULL;             -- Next registration step (200 only)
    /* ------------------------------------------------------------------
       Constants
       ------------------------------------------------------------------ */
    DECLARE @PassPhrase         VARCHAR(100)   = 'KTS';            -- Passphrase for token decryption (see risk b)
    DECLARE @Now                DATETIME       = GETDATE();        -- Single timestamp for the whole call
    DECLARE @CompletedStep      VARCHAR(20)    = 'GKYCV';          -- Step written to the token on success
    DECLARE @AuditAction        VARCHAR(50)    = 'VERIFY_OTP';     -- Niv_Admin_Audit_Logs.action
    DECLARE @AuditModule        VARCHAR(100)   = 'Staff Registration';       -- Niv_Admin_Audit_Logs.module_name
    DECLARE @AuditEntityType    VARCHAR(50)    = 'StaffRegistrationToken';   -- Niv_Admin_Audit_Logs.entity_type
    /* ------------------------------------------------------------------
       Session validation results
       ------------------------------------------------------------------ */
    DECLARE @RoleId             BIGINT         = NULL;
    DECLARE @AdminId            BIGINT         = NULL;
    DECLARE @FnErrorCode        INT            = NULL;
    DECLARE @FnErrorMsg         VARCHAR(500)   = NULL;
    /* ------------------------------------------------------------------
       Token lookup results
       ------------------------------------------------------------------ */
    DECLARE @SessionId          BIGINT         = NULL;             -- NULL = token not found
    DECLARE @VendorId           BIGINT         = NULL;
    DECLARE @RegistrationStatus VARCHAR(10)    = NULL;             -- 'Y' = completed
    DECLARE @TokenStatus        VARCHAR(20)    = NULL;             -- 'A' = active, 'N' = closed
    /* ------------------------------------------------------------------
       OTP result
       ------------------------------------------------------------------ */
    DECLARE @IsValid            BIT            = 0;
    -- Swallows the result sets returned by usp_verify_otp_staff
    DECLARE @OtpResult          TABLE (is_valid INT, [message] NVARCHAR(MAX));
    /* ------------------------------------------------------------------
       Transaction bookkeeping
       ------------------------------------------------------------------ */
    DECLARE @RowCnt             INT            = 0;                -- Rows closed in the UPDATE step
    DECLARE @TranStartedHere    BIT            = 0;                -- 1 = this proc opened the transaction
    -- Filled by OUTPUT in the UPDATE step (row count + old values for the audit log)
    DECLARE @Updated            TABLE
    (
        session_ID                    BIGINT,
        old_is_registration_completed VARCHAR(10),
        old_isactive                  VARCHAR(20),
        old_current_step              VARCHAR(50)
    );
    DECLARE @OldCompleted       VARCHAR(10)    = NULL;
    DECLARE @OldIsActive        VARCHAR(20)    = NULL;
    DECLARE @OldStep            VARCHAR(50)    = NULL;
    DECLARE @OldValueJson       NVARCHAR(MAX)  = NULL;             -- Audit: state before the update
    DECLARE @NewValueJson       NVARCHAR(MAX)  = NULL;             -- Audit: state after the update
    /* ------------------------------------------------------------------
       Error details captured in CATCH (for logging)
       ------------------------------------------------------------------ */
    DECLARE @ErrNumber          INT              = NULL;
    DECLARE @ErrMessage         NVARCHAR(4000)   = NULL;
    DECLARE @ErrLine            INT              = NULL;
    DECLARE @ErrProcedure       NVARCHAR(200)    = NULL;           -- Proc where the error was raised
    DECLARE @TraceId            UNIQUEIDENTIFIER = NULL;           -- Written to Niv_Error_Log.trace_id
    /* ------------------------------------------------------------------
       Permissions that allow this operation (single source of truth for step 3)
       ------------------------------------------------------------------ */
    DECLARE @AllowedPermissions TABLE (permission_id INT PRIMARY KEY);
    INSERT INTO @AllowedPermissions (permission_id)
    VALUES (3), (23), (43), (63);
    BEGIN TRY
        /* ------------------------------------------------------------------
           1. Normalise input (trim, NULL -> empty string)
           ------------------------------------------------------------------ */
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        SET @otp           = LTRIM(RTRIM(ISNULL(@otp, '')));
        SET @staffregtoken = LTRIM(RTRIM(ISNULL(@staffregtoken, '')));
        SET @identifier    = LTRIM(RTRIM(ISNULL(@identifier, '')));
        SET @otptype       = LTRIM(RTRIM(ISNULL(@otptype, '')));
        /* ------------------------------------------------------------------
           2. Input validation  ->  400 Bad Request
              First failing rule wins.
           ------------------------------------------------------------------ */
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
        ELSE IF LEN(@ipadd) > 45
        BEGIN
            -- Audit table column ip_address is VARCHAR(45) (max length of an IPv6 address)
            SET @StatusCode = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'ip_address';
            SET @Message    = N'IP address is invalid.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'device_info';
            SET @Message    = N'Device information is required.';
        END
        ELSE IF @otp = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'otp';
            SET @Message    = N'OTP is required for verification.';
        END
        ELSE IF @staffregtoken = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'staff_reg_token';
            SET @Message    = N'Staff registration token is required. Please try again later.';
        END
        ELSE IF @identifier = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'identifier';
            SET @Message    = N'Identifier is required.';
        END
        ELSE IF @otptype = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'otp_type';
            SET @Message    = N'OTP type is required.';
        END
        /* ------------------------------------------------------------------
           3. Session validation  ->  401 Unauthorized / 403 Forbidden
              fn_ValidateAdminSession returns role, admin id and an error code.
           ------------------------------------------------------------------ */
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
                -- Function returned no row
                SET @StatusCode = 401;
                SET @ErrorCode  = 'UNAUTHORIZED';
                SET @ErrorField = 'session_token';
                SET @Message    = N'Invalid or expired session.';
            END
            ELSE IF @FnErrorCode <> 200
            BEGIN
                -- Pass through 4xx codes from the function; anything else is treated as 401
                SET @StatusCode = CASE WHEN @FnErrorCode BETWEEN 400 AND 499
                                       THEN @FnErrorCode
                                       ELSE 401
                                  END;
                SET @ErrorCode  = CASE WHEN @StatusCode = 403 THEN 'FORBIDDEN' ELSE 'UNAUTHORIZED' END;
                SET @ErrorField = 'session_token';
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
            END
        END
        /* ------------------------------------------------------------------
           4. Authorisation  ->  403 Forbidden
              The role must hold at least one of the permissions listed in
              @AllowedPermissions.
           ------------------------------------------------------------------ */
        IF @StatusCode = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Role_Permissions AS rp
                           JOIN   @AllowedPermissions      AS ap
                                  ON ap.permission_id = rp.permission_id
                           WHERE  rp.role_id = @RoleId)
        BEGIN
            SET @StatusCode = 403;
            SET @ErrorCode  = 'FORBIDDEN';
            SET @Message    = N'You are not allowed to perform this operation.';
        END
        /* ------------------------------------------------------------------
           5. Staff registration token lookup  ->  404 / 409 / 410 / 422
           ------------------------------------------------------------------ */
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @SessionId          = t.session_ID,
                   @VendorId           = t.vid,
                   @RegistrationStatus = t.is_registration_completed,
                   @TokenStatus        = t.isactive
            FROM   dbo.NIV_Staff_Registration_Token AS t
            WHERE  CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, t.session_token)) = @staffregtoken
            ORDER BY t.session_ID DESC;          -- deterministic if duplicates ever exist
            IF @SessionId IS NULL
            BEGIN
                -- No row matched the supplied staff registration token
                SET @StatusCode = 404;
                SET @ErrorCode  = 'NOT_FOUND';
                SET @ErrorField = 'staff_reg_token';
                SET @Message    = N'Staff user registration has not been started.';
            END
            ELSE IF @RegistrationStatus = 'Y'
            BEGIN
                SET @StatusCode = 409;
                SET @ErrorCode  = 'CONFLICT';
                SET @Message    = N'Staff user registration is already completed.';
            END
            ELSE IF ISNULL(@TokenStatus, '') <> 'A'
            BEGIN
                -- Only 'A' (active) may continue; 'N' or any other value means closed
                SET @StatusCode = 410;
                SET @ErrorCode  = 'GONE';
                SET @Message    = N'Staff user registration token is closed.';
            END
            ELSE IF @VendorId IS NULL
            BEGIN
                -- Without a vendor the OTP cannot be verified
                SET @StatusCode = 422;
                SET @ErrorCode  = 'UNPROCESSABLE_ENTITY';
                SET @Message    = N'Staff user registration token is not linked to a vendor.';
            END
        END
        /* ------------------------------------------------------------------
           6. OTP verification  ->  400 Bad Request
              Runs OUTSIDE the transaction on purpose (see risk c): failed-attempt
              counters inside usp_verify_otp_staff must not be rolled back.
              INSERT ... EXEC captures (and discards) any result sets the procedure
              returns, so the caller receives only the JSON document. The OUTPUT
              parameter still works.
           ------------------------------------------------------------------ */
        IF @StatusCode = 200
        BEGIN
            INSERT INTO @OtpResult (is_valid, [message])
            EXEC dbo.usp_verify_otp_staff
                 @vendor_id  = @VendorId,
                 @identifier = @identifier,
                 @otp_type   = @otptype,
                 @otp        = @otp,
                 @is_valid   = @IsValid OUTPUT;
            IF ISNULL(@IsValid, 0) <> 1
            BEGIN
                SET @StatusCode = 400;
                SET @ErrorCode  = 'INVALID_OTP';
                SET @ErrorField = 'otp';
                SET @Message    = N'Invalid or expired OTP.';
            END
        END
        /* ------------------------------------------------------------------
           7. Complete the registration + audit log (single transaction)
              Conditions in the WHERE clause make the update safe under concurrency:
              only one caller can move the token from active to completed.
           ------------------------------------------------------------------ */
        IF @StatusCode = 200
        BEGIN
            -- Open a transaction only if the caller has not already opened one
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @TranStartedHere = 1;
            END
            UPDATE dbo.NIV_Staff_Registration_Token WITH (ROWLOCK)
            SET    is_registration_completed = 'Y',
                   isactive                  = 'N',
                   current_step              = @CompletedStep,
                   ip_address                = @ipadd,
                   user_agent                = @dinfo
            OUTPUT inserted.session_ID,
                   deleted.is_registration_completed,
                   deleted.isactive,
                   deleted.current_step
            INTO   @Updated (session_ID,
                             old_is_registration_completed,
                             old_isactive,
                             old_current_step)
            WHERE  session_ID                = @SessionId
              AND  isactive                  = 'A'
              AND  ISNULL(is_registration_completed, 'N') <> 'Y';
            SELECT @RowCnt = COUNT(*) FROM @Updated;
            IF @RowCnt = 1
            BEGIN
                -- Old values (from OUTPUT deleted.*) for the audit trail
                SELECT @OldCompleted = u.old_is_registration_completed,
                       @OldIsActive  = u.old_isactive,
                       @OldStep      = u.old_current_step
                FROM   @Updated AS u;
                SET @OldValueJson = (SELECT @OldCompleted AS is_registration_completed,
                                            @OldIsActive  AS isactive,
                                            @OldStep      AS current_step
                                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
                SET @NewValueJson = (SELECT 'Y'            AS is_registration_completed,
                                            'N'            AS isactive,
                                            @CompletedStep AS current_step
                                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
                -- Audit row; admin_audit_log_id is an identity column.
                -- society_id is NULL: the token is scoped to a vendor, not a society.
                INSERT INTO dbo.Niv_Admin_Audit_Logs
                       (admin_user_id, society_id, action, module_name, entity_type,
                        entity_id, old_value_json, new_value_json, ip_address,
                        user_agent, created_at)
                VALUES (@AdminId, NULL, @AuditAction, @AuditModule, @AuditEntityType,
                        @SessionId, @OldValueJson, @NewValueJson, @ipadd,
                        @dinfo, @Now);
                IF @TranStartedHere = 1
                    COMMIT TRANSACTION;
                SET @NextStep = @CompletedStep;
                SET @Message  = N'OTP verified successfully.';
            END
            ELSE
            BEGIN
                -- Token changed state concurrently; nothing was written
                IF @TranStartedHere = 1
                    ROLLBACK TRANSACTION;
                SET @StatusCode = 409;
                SET @ErrorCode  = 'CONFLICT';
                SET @Message    = N'Staff registration was already completed or closed.';
            END
        END
    END TRY
    BEGIN CATCH
        /* ------------------------------------------------------------------
           Unexpected error  ->  500 Internal Server Error
           1. capture error details, 2. roll back what this proc started,
           3. log to Niv_Error_Log, 4. return a generic message + reference id.
           Internal error text is never returned to the caller.
           ------------------------------------------------------------------ */
        SET @ErrNumber    = ERROR_NUMBER();
        SET @ErrMessage   = LEFT(ERROR_MESSAGE(), 4000);
        SET @ErrLine      = ERROR_LINE();
        SET @ErrProcedure = COALESCE(ERROR_PROCEDURE(), OBJECT_NAME(@@PROCID));
        SET @TraceId      = NEWID();
        -- Roll back only a transaction this proc opened (never the caller's)
        IF @TranStartedHere = 1 AND @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        -- Logging must never mask the original error: failures here are ignored
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@TraceId, @ErrProcedure, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Intentionally empty (e.g. caller's transaction is doomed and cannot log)
            SET @ReferenceId = @ReferenceId;
        END CATCH
        SET @StatusCode  = 500;
        SET @ErrorCode   = 'INTERNAL_ERROR';
        SET @ErrorField  = NULL;
        SET @NextStep    = NULL;
        SET @ReferenceId = CONVERT(VARCHAR(36), @TraceId);
        SET @Message     = N'An unexpected error occurred. Please contact support with the reference id.';
    END CATCH
    /* ------------------------------------------------------------------
       8. JSON response (single exit point)
          NULL properties are omitted by FOR JSON PATH, so success responses carry
          "data" only and error responses carry "error" only.
       ------------------------------------------------------------------ */
    IF @StatusCode = 200
    BEGIN
        SELECT CAST(1 AS BIT)                                       AS [success],
               @StatusCode                                          AS [statusCode],
               @Message                                             AS [message],
               @NextStep                                            AS [data.nextStep],
               CONVERT(VARCHAR(33), SYSUTCDATETIME(), 127) + 'Z'    AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
    END
    ELSE
    BEGIN
        SELECT CAST(0 AS BIT)                                       AS [success],
               @StatusCode                                          AS [statusCode],
               @Message                                             AS [message],
               @ErrorCode                                           AS [error.code],
               @ErrorField                                          AS [error.field],
               @ReferenceId                                         AS [error.referenceId],
               CONVERT(VARCHAR(33), SYSUTCDATETIME(), 127) + 'Z'    AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
    END
END
GO
