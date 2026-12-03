/****** Object:  StoredProcedure [dbo].[NIV_Guard_Registration_OTP_Verification]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  2026-10-24
-- Modified by:  Venkata Ramana
-- Modified on:  2026-10-25
-- Modified by:  Venkata Ramana
-- Modified on:  2026-10-24
-- Description:  Verifies the OTP submitted during guard registration.
--               Flow:
--                 1. Validate and trim the input parameters.
--                 2. Validate the admin session (fn_ValidateAdminSession).
--                 3. Check that the admin's role holds a required permission.
--                 4. Locate the guard registration token and check its state.
--                 5. Verify the OTP (usp_verify_otp_guard).
--                 6. On success, close the token inside a transaction.
--
-- Returns:      A single JSON document (one row, one column). Shape:
--               {
--                 "success"     : true | false,
--                 "status_code" : 200 | 400 | 401 | 403 | 404 | 409 | 410 | 500,
--                 "message"     : "Human readable message",
--                 "data"        : { "next_step": "GKYCV" }   -- null on failure
--                 "error"       : { "code": "...", "field": "..." }   -- null on success
--                 "reference_id": "GUID"                     -- only on 500, matches Niv_Error_Log.trace_id
--                 "timestamp"   : "2026-10-24T10:15:30.123Z" -- UTC, ISO 8601
--               }
--
-- HTTP status codes used:
--               200 OK                    OTP verified and token closed
--               400 Bad Request           Missing parameter or invalid / expired OTP
--               401 Unauthorized          Invalid or expired admin session
--               403 Forbidden             Role lacks the required permission
--               404 Not Found             Guard registration token not found
--               409 Conflict              Registration already completed (or changed concurrently)
--               410 Gone                  Guard registration token is closed
--               500 Internal Server Error Unexpected database error
--
-- Change log:
--               2026-10-25  Removed @@ROWCOUNT from step 2 (session validation). Reading it
--                           raised error 4083 ("connection was recovered and rowcount ... is not
--                           available") on a recovered connection and produced a false 500.
--                           The NULL check on the returned error code already covers "no row".
--                           Step 6 now counts updated rows with an OUTPUT ... INTO table
--                           variable instead of @@ROWCOUNT, for the same reason.
--                           Inner FOR JSON now uses INCLUDE_NULL_VALUES so "field" is always
--                           present in the error object (stable contract).
--               2026-10-24  Declared @Now (was used but never declared in the original).
--                           Corrected token status check: the UPDATE required isactive = 'A',
--                           but only 'N' was rejected earlier, so any other value passed the
--                           check and the UPDATE silently affected zero rows. Now only 'A' passes.
--                           Added a row-count check after the UPDATE (a failed update was
--                           previously reported as success).
--                           Wrapped the UPDATE in BEGIN TRAN / COMMIT with rollback in CATCH,
--                           plus SET XACT_ABORT ON.
--                           Replaced 401 with correct codes: 404 (token not found),
--                           409 (already completed), 410 (token closed).
--                           Replaced the 4-column result set with a JSON response envelope.
--                           Added ORDER BY to the TOP (1) token lookup (deterministic result).
--                           Corrected spelling (Authorisation -> Authorization, "Cahnge",
--                           "indetation", and user-facing messages).
--                           Removed the stray TODO and the hard-coded permission list inside the
--                           query (moved to a documented table variable).
--                           Added an error reference id; CATCH now writes the error to
--                           dbo.Niv_Error_Log (trace_id = reference_id returned to the caller).
-- =============================================
CREATE   PROCEDURE [dbo].[NIV_Guard_Registration_OTP_Verification]
    @session_token VARCHAR(512),
    @ipadd         VARCHAR(500),
    @dinfo         VARCHAR(500),
    @otp           VARCHAR(10),
    @guard_token   VARCHAR(MAX),
    @identifier    VARCHAR(500),   -- Must match the length used in the OTP generate procedure
    @otptype       VARCHAR(50)     -- Must match the length used in the OTP generate procedure
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;             -- Any run-time error doomed-rolls back the open transaction
    /* ------------------------------------------------------------------
       Variable declarations
       ------------------------------------------------------------------ */
    -- Response values (everything returned to the caller is built from these)
    DECLARE @StatusCode         INT            = 200;              -- HTTP status code
    DECLARE @ErrorCode          VARCHAR(50)    = NULL;             -- Machine readable error code
    DECLARE @ErrorField         VARCHAR(100)   = NULL;             -- Offending field (if any)
    DECLARE @Message            NVARCHAR(2048) = N'Success';       -- Human readable message
    DECLARE @ReferenceId        VARCHAR(36)    = NULL;             -- Error reference (500 only)
    DECLARE @NextStep           VARCHAR(20)    = NULL;             -- Next registration step (200 only)
    -- Constants
    DECLARE @PassPhrase         VARCHAR(100)   = 'KTS';            -- Passphrase for token decryption
    DECLARE @Now                DATETIME       = GETDATE();        -- Single timestamp for the whole call
    DECLARE @CompletedStep      VARCHAR(20)    = 'GKYCV';          -- Step written to the token on success
    -- Session validation results
    DECLARE @RoleId             BIGINT         = NULL;
    DECLARE @AdminId            BIGINT         = NULL;
    DECLARE @FnErrorCode        INT            = NULL;
    DECLARE @FnErrorMsg         VARCHAR(500)   = NULL;
    -- Token lookup results
    DECLARE @SessionId          BIGINT         = NULL;             -- NULL = token not found
    DECLARE @VendorId           BIGINT         = NULL;
    DECLARE @RegistrationStatus VARCHAR(10)    = NULL;             -- 'Y' = completed
    DECLARE @TokenStatus        VARCHAR(20)    = NULL;             -- 'A' = active, 'N' = closed
    -- OTP result
    DECLARE @IsValid            BIT            = 0;
    DECLARE @OtpResult          TABLE (is_valid INT, [message] NVARCHAR(MAX));  -- swallows usp_verify_otp_guard's own SELECTs
    -- Transaction bookkeeping
    DECLARE @RowCnt             INT            = 0;                -- Rows closed in step 6
    DECLARE @TranStartedHere    BIT            = 0;                -- 1 = this proc opened the transaction
    DECLARE @Updated            TABLE (session_ID BIGINT);         -- Filled by OUTPUT in step 6 (row count source)
    -- Error details captured in CATCH (for logging)
    DECLARE @ErrNumber          INT              = NULL;
    DECLARE @ErrMessage         NVARCHAR(4000)   = NULL;
    DECLARE @ErrLine            INT              = NULL;
    DECLARE @ErrProcedure       NVARCHAR(200)    = NULL;           -- Proc where the error was raised
    DECLARE @TraceId            UNIQUEIDENTIFIER = NULL;           -- Written to Niv_Error_Log.trace_id
    -- Permissions that allow this operation (single source of truth for the check in step 3)
    DECLARE @AllowedPermissions TABLE (permission_id INT PRIMARY KEY);
    INSERT INTO @AllowedPermissions (permission_id)
    VALUES (3), (23), (43), (63);
    BEGIN TRY
        /* ------------------------------------------------------------------
           Normalize the input: NULL -> '' and trim both ends so that every
           later check only has to test for an empty string.
           ------------------------------------------------------------------ */
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        SET @otp           = LTRIM(RTRIM(ISNULL(@otp, '')));
        SET @guard_token   = LTRIM(RTRIM(ISNULL(@guard_token, '')));
        SET @identifier    = LTRIM(RTRIM(ISNULL(@identifier, '')));
        SET @otptype       = LTRIM(RTRIM(ISNULL(@otptype, '')));
        /* ------------------------------------------------------------------
           1. Input validation  ->  400 Bad Request
              Only the first failing parameter is reported.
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
        ELSE IF @guard_token = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'guard_token';
            SET @Message    = N'Guard token is required. Please try again later.';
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
            SET @ErrorField = 'otptype';
            SET @Message    = N'OTP type is required.';
        END
        /* ------------------------------------------------------------------
           2. Session validation  ->  401 Unauthorized
              fn_ValidateAdminSession returns the role, admin id and its own
              error code/message. Its 4xx codes are passed through; anything
              else is reported as 401.
              @@ROWCOUNT is deliberately NOT used here: on a recovered
              connection reading it raises error 4083. If the function returns
              no row, the variables stay NULL, so @FnErrorCode IS NULL
              covers that case.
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
        /* ------------------------------------------------------------------
           3. Authorization  ->  403 Forbidden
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
           4. Guard registration token check (read only, no transaction)
              The stored token is encrypted, so it is decrypted per row and
              compared with the supplied token.
              NOTE: this comparison is not index-friendly (full scan). Storing
              a SHA-256 hash of the token in an indexed column would avoid it.
           ------------------------------------------------------------------ */
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @SessionId          = t.session_ID,
                   @VendorId           = t.vid,
                   @RegistrationStatus = t.is_registration_completed,
                   @TokenStatus        = t.isactive
            FROM   dbo.NIV_Guard_Registration_Token AS t
            WHERE  CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, t.session_token)) = @guard_token
            ORDER BY t.session_ID DESC;          -- deterministic if duplicates ever exist
            IF @SessionId IS NULL
            BEGIN
                -- No row matched the supplied guard token
                SET @StatusCode = 404;
                SET @ErrorCode  = 'NOT_FOUND';
                SET @Message    = N'Guard registration has not been started.';
            END
            ELSE IF @RegistrationStatus = 'Y'
            BEGIN
                SET @StatusCode = 409;
                SET @ErrorCode  = 'CONFLICT';
                SET @Message    = N'Guard registration is already completed.';
            END
            ELSE IF ISNULL(@TokenStatus, '') <> 'A'
            BEGIN
                -- Only 'A' (active) may continue; 'N' or any other value means closed
                SET @StatusCode = 410;
                SET @ErrorCode  = 'GONE';
                SET @Message    = N'Guard registration token is closed.';
            END
        END
        /* ------------------------------------------------------------------
           5. Verify the OTP
              Called OUTSIDE the transaction on purpose: the OTP procedure
              normally records failed attempts. If that work were inside our
              transaction, a failed OTP (where we stop and roll back) would
              also erase the attempt counter and allow unlimited guessing.
              usp_verify_otp_guard must not return its own result set,
              otherwise the caller would receive more than the JSON document.
           ------------------------------------------------------------------ */
        IF @StatusCode = 200
        BEGIN
            -- INSERT ... EXEC captures (and discards) any result sets the procedure returns,
            -- so the caller receives only the JSON document. The OUTPUT parameter still works.
            INSERT INTO @OtpResult (is_valid, [message])
            EXEC dbo.usp_verify_otp_guard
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
           6. Close the token  ->  BEGIN TRAN ... COMMIT
              The WHERE clause re-checks the token state, so if another request
              completed it between step 4 and now, zero rows are updated and
              we return 409 instead of a false success.
              Rows affected are counted through OUTPUT ... INTO (not @@ROWCOUNT).
           ------------------------------------------------------------------ */
        IF @StatusCode = 200
        BEGIN
            -- Open a transaction only if the caller has not already opened one
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @TranStartedHere = 1;
            END
            UPDATE dbo.NIV_Guard_Registration_Token WITH (ROWLOCK)
            SET    is_registration_completed = 'Y',
                   isactive                  = 'N',
                   current_step              = @CompletedStep,
                   ip_address                = @ipadd,
                   user_agent                = @dinfo
            OUTPUT inserted.session_ID INTO @Updated (session_ID)
            WHERE  session_ID                = @SessionId
              AND  isactive                  = 'A'
              AND  ISNULL(is_registration_completed, 'N') <> 'Y';
            SELECT @RowCnt = COUNT(*) FROM @Updated;
            IF @RowCnt = 1
            BEGIN
                SET @NextStep = @CompletedStep;
                SET @Message  = N'OTP verified successfully.';
                IF @TranStartedHere = 1
                    COMMIT TRANSACTION;
            END
            ELSE
            BEGIN
                -- Token changed state concurrently; nothing was written
                IF @TranStartedHere = 1
                    ROLLBACK TRANSACTION;
                SET @StatusCode = 409;
                SET @ErrorCode  = 'CONFLICT';
                SET @Message    = N'Guard registration was already completed or closed.';
            END
        END
    END TRY
    BEGIN CATCH
        -- Capture the error details before anything can reset them
        SET @ErrNumber    = ERROR_NUMBER();
        SET @ErrMessage   = ERROR_MESSAGE();
        SET @ErrLine      = ERROR_LINE();
        -- Name of the proc that actually raised the error (may be a nested proc such as
        -- usp_verify_otp_guard). Falls back to this proc for errors raised directly in it.
        SET @ErrProcedure = ISNULL(ERROR_PROCEDURE(),
                                   QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID)));
        -- Roll back only a transaction this procedure started
        IF @TranStartedHere = 1 AND XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @TraceId     = NEWID();
        SET @StatusCode  = 500;
        SET @ErrorCode   = 'INTERNAL_ERROR';
        SET @ErrorField  = NULL;
        SET @NextStep    = NULL;
        SET @ReferenceId = CONVERT(VARCHAR(36), @TraceId);          -- same GUID the caller sees
        SET @Message     = N'Something went wrong. Please try again later.';
        -- Log the error AFTER the rollback above. Wrapped in its own TRY/CATCH so that a
        -- logging failure (e.g. the caller's outer transaction is doomed) can never prevent
        -- the 500 JSON response from being returned.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@TraceId, @ErrProcedure, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Intentionally swallowed: the original error is what the caller needs to see.
        END CATCH
    END CATCH
    /* ------------------------------------------------------------------
       Response: one JSON document built from the variables above.
       - JSON_QUERY keeps the nested objects as real JSON (not escaped text).
       - INCLUDE_NULL_VALUES (outer and inner) keeps every key present so
         clients get a stable contract.
       ------------------------------------------------------------------ */
    SELECT
        CAST(CASE WHEN @StatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS success,
        @StatusCode                                                              AS status_code,
        @Message                                                                 AS [message],
        JSON_QUERY(CASE WHEN @StatusCode BETWEEN 200 AND 299
                        THEN (SELECT @NextStep AS next_step
                              FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES)
                   END)                                                          AS [data],
        JSON_QUERY(CASE WHEN @StatusCode >= 400
                        THEN (SELECT @ErrorCode  AS code,
                                     @ErrorField AS field
                              FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES)
                   END)                                                          AS error,
        @ReferenceId                                                             AS reference_id,
        FORMAT(SYSUTCDATETIME(), 'yyyy-MM-ddTHH:mm:ss.fffZ')                     AS [timestamp]
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES;
END
GO
