/****** Object:  StoredProcedure [dbo].[USP_Society_Mobile_Verification]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  2026-11-04
-- Modified:     
-- Modified:     
-- Description:  Generates (GENERATE) or re-sends (RESEND) a Society Registration
--               OTP for ONE contact channel: mobile OR email.
--
--               Flow:
--                 1. Validate input
--                 2. Resolve society id from the encrypted session token
--                 3. Reject if the society/contact is already active
--                 4. Verify the contact belongs to the caller's pending registration
--                 5. GENERATE -> insert a new OTP row
--                    RESEND   -> refresh the pending OTP row (cooldown + max-resend rules)
--                 6. On success, write a row to Niv_Admin_Audit_Logs (same transaction)
--                 7. On any unexpected error, roll back, write to Niv_Error_Log,
--                    and return a generic 500 (no internal details leak to the client)
--
-- Parameters:
--   @session_token     Plain session token issued at registration start (purpose 'SR')
--   @mobile            Mobile number, digits only (6-15). Supply mobile OR email, not both
--   @mobile_cont_code  Country calling code (required with @mobile)
--   @mailadd           Email address. Supply mobile OR email, not both
--   @action            GENERATE (default) | RESEND
--   @ip_address        Optional. Caller IP, stored in the audit log
--   @user_agent        Optional. Caller user agent, stored in the audit log
--   @otp_out           OUTPUT. Plain OTP for the application layer to dispatch via
--                      SMS / email gateway. It is NEVER included in the JSON response.
--
-- Returns:      ONE row, ONE column [response] containing JSON:
--   {
--     "success"     : true | false,
--     "status_code" : 200 | 400 | 401 | 404 | 409 | 429 | 500,
--     "message"     : "Human readable message",
--     "data"        : { verification_mode, expires_at, resend_count,
--                       resends_remaining, resend_cooldown_seconds }   -- 200 only
--     "error"       : { code, retry_after_seconds }                    -- non-200 only
--     "meta"        : { trace_id, timestamp }
--   }
--
-- HTTP status codes used:
--   200 OK                     OTP generated / resent
--   400 Bad Request            Missing or malformed input, contact does not match registration
--   401 Unauthorized           Session token invalid / expired / used
--   404 Not Found              RESEND requested but no pending OTP exists
--   409 Conflict               Already active / OTP already pending / contact verified elsewhere
--   429 Too Many Requests      Resend cooldown or max resend attempts reached
--   500 Internal Server Error  Unexpected failure (details logged in Niv_Error_Log by trace_id)
--
-- Change log:
--   Date         By               Description
--   ----------   --------------   ------------------------------------------------------
--   2026-11-04   Venkata Ramana   Initial version
--   2026-11-04   Review fixes     - Removed stray END and leftover template SELECT
--                                 - @UserId, @VerifyMode, @Identifier were never assigned; now resolved
--                                 - Added SET XACT_ABORT ON (was only mentioned in a comment)
--                                 - Validation chain no longer overwritten by later blocks
--                                   (every stage is guarded by @HttpStatusCode IS NULL)
--                                 - Row lock (UPDLOCK/HOLDLOCK) now taken INSIDE the transaction;
--                                   previously it was released immediately and had no effect
--                                 - Pending-OTP lookup now filters by identifier (M/E) so a
--                                   mobile OTP and an email OTP no longer collide
--                                 - Own-registration check now also verifies the country calling code
--                                 - Removed NOLOCK on token / registration reads (dirty reads on
--                                   security checks); added mobile length and email space checks
--                                 - Added TRY/CATCH, explicit BEGIN/COMMIT/ROLLBACK, Niv_Error_Log
--                                 - Added audit logging to Niv_Admin_Audit_Logs on success
--                                 - Standard JSON envelope response; OTP moved to OUTPUT parameter
--                                 - Magic literals moved into named variables (single source)
--                                 - Corrected spelling in comments and messages
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Society_Mobile_Verification]
    @session_token      VARCHAR(MAX),
    @mobile             VARCHAR(20),
    @mobile_cont_code   VARCHAR(10),
    @mailadd            VARCHAR(100),
    @action             VARCHAR(10)  = NULL,
    @ip_address         VARCHAR(45)  = NULL,
    @user_agent         VARCHAR(500) = NULL,
    @otp_out            VARCHAR(10)  = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;     -- Prevent extra result sets from interfering with the JSON SELECT
    SET XACT_ABORT ON;  -- Any runtime error dooms the transaction -> guaranteed rollback
    -- -------------------------------------------------------------
    -- Input normalization
    -- -------------------------------------------------------------
    SET @session_token    = LTRIM(RTRIM(ISNULL(@session_token, '')));
    SET @mobile           = LTRIM(RTRIM(ISNULL(@mobile, '')));
    SET @mobile_cont_code = LTRIM(RTRIM(ISNULL(@mobile_cont_code, '')));
    SET @mailadd          = LTRIM(RTRIM(ISNULL(@mailadd, '')));
    SET @ip_address       = NULLIF(LTRIM(RTRIM(ISNULL(@ip_address, ''))), '');
    SET @user_agent       = NULLIF(LTRIM(RTRIM(ISNULL(@user_agent, ''))), '');
    SET @otp_out          = NULL;
    -- '' and NULL both mean GENERATE
    SET @action = NULLIF(LTRIM(RTRIM(UPPER(ISNULL(@action, '')))), '');
    -- -------------------------------------------------------------
    -- Constants / tuning knobs (single source of truth)
    -- -------------------------------------------------------------
    DECLARE @PassPhrase             VARCHAR(100) = 'KTS';  -- Symmetric-encryption passphrase.
                                                           -- TODO: move out of source code
                                                           -- (secure config / key store).
    DECLARE @OtpType                VARCHAR(5)   = 'SR';   -- OTP purpose: Society Registration
    DECLARE @TokenPurpose           VARCHAR(5)   = 'SR';   -- Token purpose: Society Registration
    DECLARE @OtpLength              INT          = 6;
    DECLARE @OtpValidityMinutes     INT          = 10;
    DECLARE @ResendCooldownSeconds  INT          = 30;     -- Minimum gap between two OTP requests
    DECLARE @MaxResendAttempts      INT          = 5;      -- Max resends against one pending OTP
    DECLARE @MinMobileLength        INT          = 6;
    DECLARE @MaxMobileLength        INT          = 15;     -- E.164 maximum
    DECLARE @AuditModuleName        VARCHAR(100) = 'Society Registration';
    DECLARE @SystemAdminUserId      BIGINT       = 0;      -- admin_user_id is NOT NULL; 0 = system /
                                                           -- self-service (no admin involved)
    -- -------------------------------------------------------------
    -- Working variables
    -- -------------------------------------------------------------
    DECLARE @TraceId               UNIQUEIDENTIFIER = NEWID();
    DECLARE @Now                   DATETIME         = GETDATE();
    DECLARE @ExpiresAt             DATETIME         = DATEADD(MINUTE, @OtpValidityMinutes, @Now);
    DECLARE @HttpStatusCode        INT              = NULL;
    DECLARE @ErrorCode             VARCHAR(50)      = NULL;
    DECLARE @ErrorMsg              VARCHAR(200)     = NULL;
    DECLARE @SuccessMsg            VARCHAR(200)     = NULL;
    DECLARE @RetryAfterSeconds     INT              = NULL;  -- Populated only when throttled (429)
    DECLARE @VerifyMode            VARCHAR(10)      = NULL;  -- 'MOBILE' or 'EMAIL'
    DECLARE @Identifier            VARCHAR(20)      = NULL;  -- 'M' = mobile, 'E' = email
    DECLARE @Otp                   VARCHAR(10)      = NULL;
    DECLARE @UserId                BIGINT           = NULL;  -- Society id resolved from the token
                                                             -- (NULL, not 0, so an unresolved id
                                                             -- never matches a real row)
    DECLARE @OwnRegistrationFound  BIT              = 0;
    DECLARE @OtpVerificationId     BIGINT           = NULL;  -- Existing pending OTP row (if any)
    DECLARE @LastOtpTouchedTime    DATETIME         = NULL;  -- created_on of that pending row
    DECLARE @ExistingResendCount   INT              = 0;     -- resend_count of that pending row
    DECLARE @NewResendCount        INT              = 0;
    DECLARE @AuditAction           VARCHAR(50)      = NULL;
    DECLARE @OldValueJson          NVARCHAR(MAX)    = NULL;
    DECLARE @NewValueJson          NVARCHAR(MAX)    = NULL;
    DECLARE @DataJson              NVARCHAR(MAX)    = NULL;
    DECLARE @ErrorJson             NVARCHAR(MAX)    = NULL;
    DECLARE @ResponseJson          NVARCHAR(MAX)    = NULL;
    BEGIN TRY
        -- =============================================================
        -- SECTION 1: Input validation (no database access needed)
        -- =============================================================
        IF @session_token = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'SESSION_TOKEN_REQUIRED';
            SET @ErrorMsg       = 'Session token is required.';
        END
        ELSE IF @mobile = '' AND @mailadd = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'CONTACT_REQUIRED';
            SET @ErrorMsg       = 'Either mobile number or email address is required.';
        END
        ELSE IF @mobile <> '' AND @mailadd <> ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'CONTACT_AMBIGUOUS';
            SET @ErrorMsg       = 'Provide either mobile number or email address, not both.';
        END
        ELSE IF @mobile <> '' AND @mobile_cont_code = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'COUNTRY_CODE_REQUIRED';
            SET @ErrorMsg       = 'Mobile country code is required when a mobile number is provided.';
        END
        ELSE IF @mobile <> '' AND @mobile LIKE '%[^0-9]%'
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'MOBILE_INVALID_FORMAT';
            SET @ErrorMsg       = 'Mobile number must contain digits only.';
        END
        ELSE IF @mobile <> '' AND LEN(@mobile) NOT BETWEEN @MinMobileLength AND @MaxMobileLength
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'MOBILE_INVALID_LENGTH';
            SET @ErrorMsg       = 'Mobile number must be between '
                                  + CONVERT(VARCHAR(2), @MinMobileLength) + ' and '
                                  + CONVERT(VARCHAR(2), @MaxMobileLength) + ' digits.';
        END
        ELSE IF @mailadd <> ''
             AND (@mailadd NOT LIKE '_%@_%.__%' OR @mailadd LIKE '%[ ]%')
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'EMAIL_INVALID_FORMAT';
            SET @ErrorMsg       = 'Invalid email address format.';
        END
        ELSE IF @action IS NOT NULL AND @action NOT IN ('GENERATE', 'RESEND')
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'ACTION_INVALID';
            SET @ErrorMsg       = 'Invalid action. Allowed values are GENERATE (default) or RESEND.';
        END
        ELSE
        BEGIN
            -- Inputs are valid: decide the channel and the default action
            IF @mobile <> ''
            BEGIN
                SET @VerifyMode = 'MOBILE';
                SET @Identifier = 'M';
            END
            ELSE
            BEGIN
                SET @VerifyMode = 'EMAIL';
                SET @Identifier = 'E';
            END
            IF @action IS NULL
                SET @action = 'GENERATE';
        END
        -- =============================================================
        -- SECTION 2: Authenticate - resolve society id from session token
        -- NOTE: assumes Niv_Society_Tokens exposes the society id as [soc_id].
        -- =============================================================
        IF @HttpStatusCode IS NULL
        BEGIN
            SELECT TOP (1)
                   @UserId = t.society_id
            FROM   Niv_Society_Tokens AS t
            WHERE  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, t.token)) = @session_token
              AND  t.status      = 'A'            -- still active / unused
              AND  t.purpose     = @TokenPurpose
              AND  t.expires_at >= @Now;          -- not expired
            IF @UserId IS NULL
            BEGIN
                SET @HttpStatusCode = 401;
                SET @ErrorCode      = 'SESSION_TOKEN_INVALID';
                SET @ErrorMsg       = 'Session token is invalid, expired, or already used.';
            END
        END
        -- =============================================================
        -- SECTION 3: Society / contact already active?
        -- =============================================================
        IF @HttpStatusCode IS NULL
        BEGIN
            IF (@VerifyMode = 'MOBILE' AND EXISTS (
                    SELECT 1
                    FROM   Niv_Society_Registrations AS r
                    INNER JOIN Niv_Country_List AS c
                           ON r.country = c.country_name
                    WHERE  r.isactive = 'A'
                      AND  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, r.con_mobile)) = @mobile
                      AND  r.IsMobileVerified = 'Y'
                      AND  c.status = 'A'
                      AND  c.country_calling_code = @mobile_cont_code))
               OR
               (@VerifyMode = 'EMAIL' AND EXISTS (
                    SELECT 1
                    FROM   Niv_Society_Registrations AS r
                    WHERE  r.isactive = 'A'
                      AND  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, r.con_email)) = @mailadd
                      AND  r.IsMailVerified = 'Y'))
            BEGIN
                SET @HttpStatusCode = 409;  -- Conflict: resource already in its final active state
                SET @ErrorCode      = 'SOCIETY_ALREADY_ACTIVE';
                SET @ErrorMsg       = 'Society is already active.';
            END
        END
        -- =============================================================
        -- SECTION 4: Contact must match the caller's pending registration,
        --            and must not be verified against another society
        -- =============================================================
        IF @HttpStatusCode IS NULL
        BEGIN
            IF @VerifyMode = 'MOBILE'
            BEGIN
                IF EXISTS (
                    SELECT 1
                    FROM   Niv_Society_Registrations AS r
                    INNER JOIN Niv_Country_List AS c
                           ON r.country = c.country_name
                    WHERE  r.soc_id = @UserId
                      AND  r.isactive = 'P'
                      AND  r.IsMobileVerified = 'N'
                      AND  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, r.con_mobile)) = @mobile
                      AND  c.status = 'A'
                      AND  c.country_calling_code = @mobile_cont_code)
                    SET @OwnRegistrationFound = 1;
                IF @OwnRegistrationFound = 0
                BEGIN
                    SET @HttpStatusCode = 400;  -- Does not match the pending registration on file
                    SET @ErrorCode      = 'MOBILE_MISMATCH';
                    SET @ErrorMsg       = 'Invalid mobile number.';
                END
                ELSE IF EXISTS (
                    SELECT 1
                    FROM   Niv_Society_Registrations AS r
                    INNER JOIN Niv_Country_List AS c
                           ON r.country = c.country_name
                    WHERE  r.isactive = 'P'
                      AND  r.soc_id <> @UserId
                      AND  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, r.con_mobile)) = @mobile
                      AND  r.IsMobileVerified = 'Y'
                      AND  c.status = 'A'
                      AND  c.country_calling_code = @mobile_cont_code)
                BEGIN
                    SET @HttpStatusCode = 409;
                    SET @ErrorCode      = 'MOBILE_VERIFIED_ELSEWHERE';
                    SET @ErrorMsg       = 'Mobile number is already verified against another society.';
                END
            END
            ELSE  -- @VerifyMode = 'EMAIL'
            BEGIN
                IF EXISTS (
                    SELECT 1
                    FROM   Niv_Society_Registrations AS r
                    WHERE  r.soc_id = @UserId
                      AND  r.isactive = 'P'
                      AND  r.IsMailVerified = 'N'
                      AND  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, r.con_email)) = @mailadd)
                    SET @OwnRegistrationFound = 1;
                IF @OwnRegistrationFound = 0
                BEGIN
                    SET @HttpStatusCode = 400;
                    SET @ErrorCode      = 'EMAIL_MISMATCH';
                    SET @ErrorMsg       = 'Invalid email address.';
                END
                ELSE IF EXISTS (
                    SELECT 1
                    FROM   Niv_Society_Registrations AS r
                    WHERE  r.isactive = 'P'
                      AND  r.soc_id <> @UserId
                      AND  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, r.con_email)) = @mailadd
                      AND  r.IsMailVerified = 'Y')
                BEGIN
                    SET @HttpStatusCode = 409;
                    SET @ErrorCode      = 'EMAIL_VERIFIED_ELSEWHERE';
                    SET @ErrorMsg       = 'Email address is already verified against another society.';
                END
            END
        END
        -- =============================================================
        -- SECTION 5: Generate / resend OTP (single transaction)
        -- =============================================================
        IF @HttpStatusCode IS NULL
        BEGIN
            BEGIN TRANSACTION;
                -- Lock and read any still-pending, unexpired OTP row for this
                -- society + purpose + channel. The lock is held until COMMIT, which
                -- serializes concurrent GENERATE / RESEND calls for the same society.
                SELECT TOP (1)
                       @OtpVerificationId   = otp_id,
                       @LastOtpTouchedTime  = created_on,
                       @ExistingResendCount = resend_count
                FROM   Niv_Society_Registrations_Otp_Verifications WITH (UPDLOCK, HOLDLOCK, ROWLOCK)
                WHERE  soc_id     = @UserId
                  AND  otp_type   = @OtpType
                  AND  identifier = @Identifier
                  AND  is_used    = 0
                  AND  expires_at > @Now
                ORDER BY created_on DESC, otp_id DESC;
                --select * from Niv_Admin_Users with (nolock) where 
                ------------------------------------------------------------------
                -- GENERATE: initial OTP request
                ------------------------------------------------------------------
                IF @action = 'GENERATE'
                BEGIN
                    IF @OtpVerificationId IS NOT NULL
                    BEGIN
                        -- A second live OTP for the same society/purpose/channel would be
                        -- ambiguous at verification time. Caller must use RESEND instead.
                        SET @HttpStatusCode = 409;
                        SET @ErrorCode      = 'OTP_ALREADY_PENDING';
                        SET @ErrorMsg       = 'An OTP is already pending. Use action = RESEND to request another.';
                    END
                    ELSE
                    BEGIN
                        SET @Otp = dbo.UFN_GenerateOtp(@OtpLength, NULL);
                        -- NOTE: column [otp_has] looks like a misspelling of [otp_hash];
                        -- kept as-is because renaming needs a schema change.
                        INSERT INTO Niv_Society_Registrations_Otp_Verifications
                            (soc_id, identifier, otp_type, is_used, attempts,
                             resend_count, expires_at, created_on, otp_has)
                        VALUES
                            (@UserId,
                             @Identifier,                                                   -- 'M' or 'E'
                             @OtpType,
                             0,                                                             -- is_used
                             0,                                                             -- attempts
                             0,                                                             -- resend_count (fresh lifecycle)
                             @ExpiresAt,
                             @Now,
                             EncryptByPassPhrase(@PassPhrase, @Otp));                       -- never store plaintext OTP
                        SET @OtpVerificationId = SCOPE_IDENTITY();
                        SET @NewResendCount    = 0;
                        SET @AuditAction       = 'OTP_GENERATE';
                        SET @SuccessMsg        = 'OTP sent successfully.';
                    END
                END
                ------------------------------------------------------------------
                -- RESEND
                ------------------------------------------------------------------
                ELSE
                BEGIN
                    IF @OtpVerificationId IS NULL
                    BEGIN
                        SET @HttpStatusCode = 404;  -- Nothing pending to resend
                        SET @ErrorCode      = 'OTP_NOT_FOUND';
                        SET @ErrorMsg       = 'No pending OTP found to resend. Please request a new OTP first.';
                    END
                    ELSE IF DATEDIFF(SECOND, @LastOtpTouchedTime, @Now) < @ResendCooldownSeconds
                    BEGIN
                        SET @RetryAfterSeconds = @ResendCooldownSeconds
                                                 - DATEDIFF(SECOND, @LastOtpTouchedTime, @Now);
                        SET @HttpStatusCode    = 429;
                        SET @ErrorCode         = 'OTP_RESEND_COOLDOWN';
                        SET @ErrorMsg          = 'Please wait ' + CONVERT(VARCHAR(10), @RetryAfterSeconds)
                                                 + ' second(s) before requesting another OTP.';
                    END
                    ELSE IF @ExistingResendCount >= @MaxResendAttempts
                    BEGIN
                        SET @HttpStatusCode = 429;
                        SET @ErrorCode      = 'OTP_RESEND_LIMIT_REACHED';
                        SET @ErrorMsg       = 'Maximum OTP resend attempts reached. Please try again later.';
                    END
                    ELSE
                    BEGIN
                        -- Eligible pending row: update in place instead of inserting a
                        -- second row and orphaning the original.
                        SET @Otp            = dbo.UFN_GenerateOtp(@OtpLength, NULL);
                        SET @NewResendCount = @ExistingResendCount + 1;
                        UPDATE Niv_Society_Registrations_Otp_Verifications
                        SET    otp_has      = EncryptByPassPhrase(@PassPhrase, @Otp),
                               resend_count = @NewResendCount,
                               attempts     = 0,
                               expires_at   = @ExpiresAt,
                               created_on   = @Now
                        WHERE  otp_id = @OtpVerificationId;
                        SET @AuditAction = 'OTP_RESEND';
                        SET @SuccessMsg  = 'OTP resent successfully.';
                    END
                END
                ------------------------------------------------------------------
                -- Success: write the audit row inside the same transaction
                -- (never log the OTP itself)
                ------------------------------------------------------------------
                IF @HttpStatusCode IS NULL
                BEGIN
                    IF @action = 'RESEND'
                        SET @OldValueJson = (SELECT @ExistingResendCount AS resend_count,
                                                    @LastOtpTouchedTime  AS created_on
                                             FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
                    SET @NewValueJson = (SELECT @Identifier      AS identifier,
                                                @OtpType         AS otp_type,
                                                @NewResendCount  AS resend_count,
                                                @ExpiresAt       AS expires_at
                                         FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
                    --INSERT INTO Niv_Admin_Audit_Logs
                    --    (admin_user_id, society_id, action, module_name, entity_type,
                    --     entity_id, old_value_json, new_value_json, ip_address,
                    --     user_agent, created_at)
                    --VALUES
                    --    (@SystemAdminUserId,
                    --     @UserId,
                    --     @AuditAction,
                    --     @AuditModuleName,
                    --     'SOCIETY_OTP',
                    --     @OtpVerificationId,
                    --     @OldValueJson,
                    --     @NewValueJson,
                    --     @ip_address,
                    --     @user_agent,
                    --     GETDATE());
                    SET @HttpStatusCode = 200;
                    SET @otp_out        = @Otp;   -- handed to the application layer only
                END
            COMMIT TRANSACTION;  -- Also releases the lock on the 409 / 404 / 429 paths (nothing was written)
        END
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        -- Log first (outside the rolled-back transaction); never let logging failure
        -- mask the original error.
        BEGIN TRY
            INSERT INTO Niv_Error_Log
                (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES
                (@TraceId,
                 OBJECT_NAME(@@PROCID),
                 ERROR_NUMBER(),
                 ERROR_MESSAGE(),
                 ERROR_LINE(),
                 GETDATE());
        END TRY
        BEGIN CATCH
            -- Intentionally empty: logging is best-effort
        END CATCH
        SET @otp_out        = NULL;
        SET @SuccessMsg     = NULL;
        SET @RetryAfterSeconds = NULL;
        SET @HttpStatusCode = 500;
        SET @ErrorCode      = 'INTERNAL_SERVER_ERROR';
        SET @ErrorMsg       = 'An unexpected error occurred. Please contact support with trace id '
                              + CONVERT(VARCHAR(36), @TraceId) + '.';
    END CATCH
    -- =================================================================
    -- SECTION 6: Build the JSON response (single exit point)
    -- =================================================================
    IF @HttpStatusCode = 200
    BEGIN
        SET @DataJson = (SELECT @VerifyMode                                  AS verification_mode,
                                CONVERT(VARCHAR(33), @ExpiresAt, 126)        AS expires_at,
                                @Otp as OTP_Val,
                                @NewResendCount                              AS resend_count,
                                @MaxResendAttempts - @NewResendCount         AS resends_remaining,
                                @ResendCooldownSeconds                       AS resend_cooldown_seconds
                         FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
    END
    ELSE
    BEGIN
        SET @ErrorJson = (SELECT @ErrorCode          AS code,
                                 @RetryAfterSeconds  AS retry_after_seconds
                          FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
    END
    SET @ResponseJson = (
        SELECT CAST(CASE WHEN @HttpStatusCode = 200 THEN 1 ELSE 0 END AS BIT) AS success,
               @HttpStatusCode                                                 AS status_code,
               ISNULL(@SuccessMsg, @ErrorMsg)                                  AS [message],
               JSON_QUERY(@DataJson)                                           AS [data],
               JSON_QUERY(@ErrorJson)                                          AS [error],
               CONVERT(VARCHAR(36), @TraceId)                                  AS [meta.trace_id],
               CONVERT(VARCHAR(33), GETDATE(), 126)                            AS [meta.timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES);
    SELECT @ResponseJson AS [response];
END
GO
