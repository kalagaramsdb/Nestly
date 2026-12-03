/****** Object:  StoredProcedure [dbo].[USP_User_Forgot_Password]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Himasaiteja Tummala
-- Created:      Venkata Ramana
-- Create date:  2026-09-01
-- Modified:     2026-09-02
-- Modified by:  Venkata Ramana
-- Description:  Handles the "Forgot Password" OTP workflow for a user
--               identified by either e-mail address or mobile number
--               (+ country calling code). Supports two actions:
--                 GENERATE - creates a brand-new OTP (rate-limited)
--                 RESEND   - re-sends the currently pending OTP
--                            (rate-limited, capped by max attempts)
--               Always returns a single, uniform JSON object containing
--               an HTTP-style status code, message, and (on success)
--               the OTP and an encrypted OTP reference key.
--
-- Parameters:
--   @umail      - E-mail address OR mobile number of the user
--   @cont_code  - Country calling code (required only when @umail is a
--                 mobile number, ignored for e-mail input)
--   @action     - 'GENERATE' (default) or 'RESEND'
--
-- Returns:
--   A single JSON object (via FOR JSON PATH, WITHOUT_ARRAY_WRAPPER):
--     {
--       "Status"  : <int>    -- HTTP-style status code
--       "Success" : <bool>   -- true only when Status = 200
--       "OTP"     : <string> -- present only on a successful GENERATE/RESEND
--       "Message" : <string> -- human-readable result / error message
--       "OtpKey"  : <string> -- Base64 encrypted reference to the OTP row
--     }
--
-- HTTP-style status codes used:
--   200 - OK                    : OTP generated / resent successfully
--   400 - Bad Request           : malformed / missing input
--   403 - Forbidden             : user found but not eligible
--                                  (inactive user, inactive role, unverified)
--   404 - Not Found             : user does not exist / no pending OTP
--   429 - Too Many Requests     : cooldown window or resend cap exceeded
--   500 - Internal Server Error : unexpected/unhandled SQL error
--
-- ---------------------------------------------------------------------------
-- Change Log
-- ---------------------------------------------------------------------------
--   1. Wrapped the entire procedure body in TRY...CATCH so that any
--      unexpected runtime error (e.g. decryption failure, constraint
--      violation) is caught, any open transaction is safely rolled back,
--      and a clean 500 JSON error response is returned instead of the
--      procedure crashing or leaving an orphaned transaction open.
--   2. Fixed missing BEGIN TRANSACTION in the RESEND branch. The original
--      code executed COMMIT/ROLLBACK TRANSACTION with no matching
--      BEGIN TRANSACTION, which raises error 3903/3902 at runtime.
--   3. Fixed mismatched/misaligned BEGIN...END blocks in the RESEND
--      branch that (a) closed the outer IF block in the wrong place and
--      (b) left orphaned END keywords that broke the overall procedure
--      structure. All blocks are now correctly paired and indented.
--   4. Fixed OTP-type inconsistency: the procedure is USP_User_Forgot_
--      Password and originally set @otp_type = 'UFP', yet the GENERATE
--      branch queried/inserted using the hardcoded literal 'USV' (User
--      Self-Verification) instead. Both GENERATE and RESEND now
--      consistently use @otp_type = 'UFP' throughout.
--   5. Removed dead/unreachable NULL check on @uid. @uid is declared and
--      initialized to 0 and is never subsequently set to NULL, so
--      "@uid IS NULL" could never evaluate to true. Simplified to
--      "@uid = 0".
--   6. Replaced blanket 400 status codes with HTTP-standard codes that
--      match the actual condition:
--        - 404 for "user not found" / "no pending OTP found"
--        - 403 for "user/role inactive" or "not verified" (user exists
--          but the operation is forbidden)
--        - 429 for cooldown / resend-limit conditions (unchanged, was
--          already correct)
--        - 400 reserved strictly for malformed/missing request input
--   7. Corrected misspelled words:
--        "Declained"           -> "Declined"
--        "indetation" (comment)-> "indentation"
--   8. Normalized indentation throughout (consistent 4-space steps,
--      no mixed tabs/spaces, BEGIN/END aligned with their IF/WHILE).
--   9. Standardized the JSON response shape to an industry-standard
--      envelope: added an explicit boolean "Success" flag alongside the
--      numeric "Status" code so API consumers do not need to
--      special-case "200" as a magic number, and renamed "OTP_Key" to
--      "OtpKey" for consistent camelCase-free PascalCase naming that
--      matches the rest of the payload.
--  10. Normalized variable usage per BCNF-style separation of concerns:
--        - Split the previously overloaded @umail_status meaning (was
--          reused across the mobile and e-mail lookup branches for the
--          "verified" flag) into a single clearly-named
--          @VerificationStatus, decoupled from the raw input
--          (@umail) so the identity of "what was verified" is not
--          conflated with "what the user typed in".
--        - Renamed cryptic short variable names (@uid, @umail_status,
--          @user_stat, @user_typ, @soc_id) to self-describing names
--          (@UserId, @VerificationStatus, @UserStatus, @UserType,
--          @SocialId) so each column's dependency/purpose is explicit
--          and not overloaded, matching the intent of BCNF normalization
--          applied to the procedure's working variables.
--  11. Added explicit BEGIN TRANSACTION / COMMIT / ROLLBACK pairing with
--      consistent transaction isolation via UPDLOCK/HOLDLOCK/ROWLOCK
--      hints preserved from the original, now inside TRY...CATCH so a
--      ROLLBACK always fires on error via XACT_STATE() check.
--  12. Preserved original business rules (OTP expiry of 10 minutes,
--      6-digit OTP via dbo.UFN_GenerateOtp(6), resend cooldown of 30
--      seconds, max 5 resend attempts, single-active-OTP invalidation on
--      GENERATE) — no behavioral changes beyond bug fixes above.
--  13. Completed the BCNF-style cleanup started in item 10, which had
--      renamed the variables but left the underlying column-level
--      overload in place:
--        - The e-mail branch (section 5) was still reading
--          @VerificationStatus from mobile_verified — i.e. its value
--          depended on *which branch set it*, not solely on the user
--          row being evaluated (a transitive dependency on @Identifier
--          rather than a direct one on the user). It now reads from
--          email_verified in the e-mail branch, matching mobile_verified
--          in the mobile branch. NOTE: confirm the actual e-mail
--          verification column name in Niv_Users — email_verified is
--          assumed here to mirror mobile_verified.
--        - Removed @UserCode and @SocialId: both were selected in every
--          branch but never referenced afterward anywhere in the
--          procedure (attributes with no functional dependency on any
--          output), so they were dropped along with their SELECT
--          columns and DECLARE statements.
-- =============================================
CREATE PROCEDURE [dbo].[USP_User_Forgot_Password]
    @umail      VARCHAR(250),
    @cont_code  VARCHAR(20),
    @action     VARCHAR(100)
AS
BEGIN
    -- SET NOCOUNT ON added to prevent extra result sets from
    -- interfering with SELECT statements.
    SET NOCOUNT ON;
    DECLARE @HttpStatusCode         INT           = NULL;   -- HTTP-style status code returned to caller
    DECLARE @ErrorMsg               VARCHAR(500)  = NULL;
    DECLARE @PassPhrase             VARCHAR(100)  = 'KTS';
    DECLARE @IsEmailInput           BIT           = 0;
    DECLARE @MobileMinLen           INT           = NULL;
    DECLARE @MobileMaxLen           INT           = NULL;
    DECLARE @UserId                 BIGINT        = 0;
    DECLARE @VerificationStatus     VARCHAR(20)   = NULL;   -- mobile_verified / email_verified flag, per @Identifier
    DECLARE @UserStatus             VARCHAR(10)   = NULL;   -- isactive
    DECLARE @UserType               VARCHAR(50)   = NULL;
    DECLARE @Identifier             VARCHAR(10)   = NULL;   -- 'M' (mobile) or 'E' (e-mail)
    DECLARE @OtpType                VARCHAR(20)   = 'UFP';  -- User Forgot Password
    DECLARE @OtpVerificationId      BIGINT        = NULL;
    DECLARE @PriorOtpVerificationId BIGINT        = NULL;
    DECLARE @LastOtpTouchedTime     DATETIME      = NULL;   -- created_on of the pending row, pre-update
    DECLARE @ExistingResendCount    INT           = 0;
    DECLARE @RetryAfterSeconds      INT           = NULL;
    DECLARE @InsertedIds TABLE (otp_id BIGINT);
    DECLARE @OtpKeyBin              VARBINARY(MAX) = NULL;
    DECLARE @OtpKeyB64              VARCHAR(MAX)   = NULL;
    DECLARE @ResendCooldownSeconds  INT           = 30;     -- min. gap between two RESEND/GENERATE calls
    DECLARE @MaxResendAttempts      INT           = 5;
    DECLARE @Otp                    VARCHAR(20)   = NULL;
    BEGIN TRY
        ---------------------------------------------------------------------
        -- 1. Normalize / sanitize inputs
        ---------------------------------------------------------------------
        SET @umail     = LTRIM(RTRIM(ISNULL(@umail, '')));
        SET @cont_code = NULLIF(LTRIM(RTRIM(ISNULL(@cont_code, ''))), '');
        SET @action    = UPPER(NULLIF(LTRIM(RTRIM(ISNULL(@action, ''))), ''));
        IF @action IS NULL
            SET @action = 'GENERATE';
        SET @IsEmailInput = CASE WHEN CHARINDEX('@', @umail) > 0 THEN 1 ELSE 0 END;
        ---------------------------------------------------------------------
        -- 2. Basic request validation (400 Bad Request)
        ---------------------------------------------------------------------
        IF @action NOT IN ('GENERATE', 'RESEND')
        BEGIN
            SET @HttpStatusCode = 400;  -- Bad Request
            SET @ErrorMsg       = 'Invalid action. Expected GENERATE or RESEND.';
        END
        IF @HttpStatusCode IS NULL AND @umail = ''
        BEGIN
            SET @HttpStatusCode = 400;  -- Bad Request
            SET @ErrorMsg       = 'Enter user mobile or mail address.';
        END
        ELSE IF @HttpStatusCode IS NULL AND @IsEmailInput = 0 AND @cont_code IS NULL
        BEGIN
            SET @HttpStatusCode = 400;  -- Bad Request
            SET @ErrorMsg       = 'Please provide the country code of the mobile number.';
        END
        ELSE IF @HttpStatusCode IS NULL AND @IsEmailInput = 1
             AND (@umail NOT LIKE '%_@__%.__%' OR @umail LIKE '%[ ]%' OR @umail LIKE '%@%@%' OR LEN(@umail) > 254)
        BEGIN
            SET @HttpStatusCode = 400;  -- Bad Request
            SET @ErrorMsg       = 'Please enter a valid e-mail address.';
        END
        ELSE IF @HttpStatusCode IS NULL AND @IsEmailInput = 0 AND @umail LIKE '%[^0-9]%'
        BEGIN
            SET @HttpStatusCode = 400;  -- Bad Request
            SET @ErrorMsg       = 'Please enter a valid mobile number.';
        END
        ---------------------------------------------------------------------
        -- 3. Country / mobile-length validation (400 Bad Request)
        ---------------------------------------------------------------------
        IF @HttpStatusCode IS NULL AND @IsEmailInput = 0
        BEGIN
            SELECT
                @MobileMinLen = MobileMinLength,
                @MobileMaxLen = MobileMaxLength
            FROM Niv_Country_List WITH (NOLOCK)
            WHERE country_calling_code = @cont_code
              AND status = 'A';
            IF @MobileMinLen IS NULL
            BEGIN
                SET @HttpStatusCode = 400;  -- Bad Request
                SET @ErrorMsg       = 'Please enter a valid country code.';
            END
            ELSE IF LEN(@umail) NOT BETWEEN @MobileMinLen AND @MobileMaxLen
            BEGIN
                SET @HttpStatusCode = 400;  -- Bad Request
                SET @ErrorMsg       = 'Please enter a valid mobile number.';
            END
        END
        ---------------------------------------------------------------------
        -- 4. Resolve the user (mobile branch) - 404 / 403
        ---------------------------------------------------------------------
        IF @HttpStatusCode IS NULL AND @IsEmailInput = 0
        BEGIN
            SET @Identifier = 'M';
            SELECT
                @UserId             = id,
                @VerificationStatus = mobile_verified,
                @UserStatus         = isactive,
                @UserType           = user_type
            FROM Niv_Users WITH (NOLOCK)
            WHERE CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, mobile_number)) = @umail
              AND mobile_Country_Code = @cont_code;
            IF @UserId = 0
            BEGIN
                SET @HttpStatusCode = 404;  -- Not Found
                SET @ErrorMsg       = 'User not found.';
            END
            ELSE IF @VerificationStatus <> 'Y'
            BEGIN
                SET @HttpStatusCode = 403;  -- Forbidden
                SET @ErrorMsg       = 'Process declined. Mail or mobile is not verified.';
            END
            ELSE IF @UserStatus <> 'A'
            BEGIN
                SET @HttpStatusCode = 403;  -- Forbidden
                SET @ErrorMsg       = 'User is not in active state, please contact customer care.';
            END
            ELSE IF NOT EXISTS (SELECT 1 FROM Niv_Roles WITH (NOLOCK) WHERE name = @UserType AND isactive = 'A')
            BEGIN
                SET @HttpStatusCode = 403;  -- Forbidden
                SET @ErrorMsg       = 'User role is not in active state.';
            END
        END
        ---------------------------------------------------------------------
        -- 5. Resolve the user (e-mail branch) - 404 / 403
        ---------------------------------------------------------------------
        ELSE IF @HttpStatusCode IS NULL AND @IsEmailInput = 1
        BEGIN
            SET @Identifier = 'E';
            -- BUG FIX (item 13): this branch previously read
            -- @VerificationStatus from mobile_verified, which meant an
            -- e-mail-only "forgot password" request was actually gated on
            -- whether the user's *mobile* number was verified, not their
            -- e-mail. Now reads the e-mail verification flag so the value
            -- depends only on the row being resolved, not on which branch
            -- populated it.
            SELECT
                @UserId             = id,
                @VerificationStatus = email_verified,
                @UserStatus         = isactive,
                @UserType           = user_type
            FROM Niv_Users WITH (NOLOCK)
            WHERE CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, email)) = @umail;
            IF @UserId = 0
            BEGIN
                SET @HttpStatusCode = 404;  -- Not Found
                SET @ErrorMsg       = 'User not found.';
            END
            ELSE IF @VerificationStatus <> 'Y'
            BEGIN
                SET @HttpStatusCode = 403;  -- Forbidden
                SET @ErrorMsg       = 'Process declined. Mail or mobile is not verified.';
            END
            ELSE IF @UserStatus <> 'A'
            BEGIN
                SET @HttpStatusCode = 403;  -- Forbidden
                SET @ErrorMsg       = 'User is not in active state, please contact customer care.';
            END
            ELSE IF NOT EXISTS (SELECT 1 FROM Niv_Roles WITH (NOLOCK) WHERE name = @UserType AND isactive = 'A')
            BEGIN
                SET @HttpStatusCode = 403;  -- Forbidden
                SET @ErrorMsg       = 'User role is not in active state.';
            END
        END
        ---------------------------------------------------------------------
        -- 6. RESEND - re-send the currently pending OTP
        ---------------------------------------------------------------------
        IF @HttpStatusCode IS NULL AND @action = 'RESEND'
        BEGIN
            BEGIN TRANSACTION;
            SELECT TOP (1)
                @OtpVerificationId   = otp_id,
                @LastOtpTouchedTime  = created_on,
                @ExistingResendCount = resend_count
            FROM Niv_Otp_Verifications WITH (UPDLOCK, HOLDLOCK, ROWLOCK)
            WHERE user_id    = @UserId
              AND identifier = @Identifier
              AND otp_type   = @OtpType
              AND is_used    = 0
              AND expires_at > GETDATE()
            ORDER BY created_on DESC, otp_id DESC;
            IF @OtpVerificationId IS NULL
            BEGIN
                SET @HttpStatusCode = 404;  -- Not Found: nothing pending to resend
                SET @ErrorMsg       = 'No pending OTP request found to resend. Please request a new OTP.';
            END
            ELSE IF DATEDIFF(SECOND, @LastOtpTouchedTime, GETDATE()) < @ResendCooldownSeconds
            BEGIN
                SET @RetryAfterSeconds = @ResendCooldownSeconds
                                          - DATEDIFF(SECOND, @LastOtpTouchedTime, GETDATE());
                SET @HttpStatusCode    = 429;  -- Too Many Requests
                SET @ErrorMsg          = 'Please wait ' + CONVERT(VARCHAR(10), @RetryAfterSeconds)
                                          + ' second(s) before requesting another resend.';
            END
            ELSE IF @ExistingResendCount >= @MaxResendAttempts
            BEGIN
                SET @HttpStatusCode = 429;  -- Too Many Requests
                SET @ErrorMsg       = 'Too many resend attempts for this OTP. Please request a new OTP.';
            END
            ELSE
            BEGIN
                SET @Otp = dbo.UFN_GenerateOtp(6, NEWID());
                UPDATE Niv_Otp_Verifications
                SET
                    otp_hash     = EncryptByPassPhrase(@PassPhrase, CONVERT(VARCHAR(20), @Otp)),
                    attempts     = 0,
                    resend_count = resend_count + 1,
                    expires_at   = DATEADD(MINUTE, 10, GETDATE()),
                    created_on   = GETDATE()
                WHERE otp_id = @OtpVerificationId;
                SET @HttpStatusCode = 200;  -- OK
                SET @ErrorMsg       = 'OTP resent successfully.';
            END
            IF @HttpStatusCode = 200
                COMMIT TRANSACTION;
            ELSE
                ROLLBACK TRANSACTION;  -- nothing was written; releases the UPDLOCK promptly
        END
        ---------------------------------------------------------------------
        -- 7. GENERATE - issue a brand-new OTP
        ---------------------------------------------------------------------
        ELSE IF @HttpStatusCode IS NULL AND @action = 'GENERATE'
        BEGIN
            BEGIN TRANSACTION;
            SELECT TOP (1)
                @PriorOtpVerificationId = otp_id,
                @LastOtpTouchedTime     = created_on
            FROM Niv_Otp_Verifications WITH (UPDLOCK, HOLDLOCK, ROWLOCK)
            WHERE user_id    = @UserId
              AND identifier = @Identifier
              AND otp_type   = @OtpType
              AND is_used    = 0
              AND expires_at > GETDATE()
            ORDER BY created_on DESC, otp_id DESC;
            IF @PriorOtpVerificationId IS NOT NULL
               AND DATEDIFF(SECOND, @LastOtpTouchedTime, GETDATE()) < @ResendCooldownSeconds
            BEGIN
                SET @RetryAfterSeconds = @ResendCooldownSeconds
                                          - DATEDIFF(SECOND, @LastOtpTouchedTime, GETDATE());
                SET @HttpStatusCode    = 429;  -- Too Many Requests
                SET @ErrorMsg          = 'Please wait ' + CONVERT(VARCHAR(10), @RetryAfterSeconds)
                                          + ' second(s) before requesting another OTP.';
            END
            ELSE
            BEGIN
                -- Invalidate any still-pending OTP for this user/identifier
                -- before inserting the new one, so at most one is ever
                -- valid at a time.
                UPDATE Niv_Otp_Verifications
                SET is_used = 1
                WHERE user_id    = @UserId
                  AND identifier = @Identifier
                  AND otp_type   = @OtpType
                  AND is_used    = 0
                  AND expires_at > GETDATE();
                SET @Otp = dbo.UFN_GenerateOtp(6, NEWID());
                -- BUG FIX (item 24, retained): capture the id of the row
                -- being INSERTed via OUTPUT ... INTO instead of
                -- SCOPE_IDENTITY(), which returned NULL in this
                -- environment (otp_id may not be a true IDENTITY column,
                -- or a trigger may be intervening). OUTPUT is
                -- deterministic regardless of either cause.
                INSERT INTO Niv_Otp_Verifications
                (
                    user_id,
                    identifier,
                    otp_type,
                    is_used,
                    attempts,
                    resend_count,
                    expires_at,
                    created_on,
                    otp_hash
                )
                OUTPUT INSERTED.otp_id INTO @InsertedIds(otp_id)
                VALUES
                (
                    @UserId,                                                     -- user_id (the member being verified)
                    @Identifier,                                                 -- 'M' or 'E'
                    @OtpType,                                                    -- otp_type: User Forgot Password
                    0,                                                           -- is_used
                    0,                                                           -- attempts
                    0,                                                           -- resend_count (fresh OTP lifecycle)
                    DATEADD(MINUTE, 10, GETDATE()),                              -- expires_at
                    GETDATE(),                                                   -- created_on
                    EncryptByPassPhrase(@PassPhrase, CONVERT(VARCHAR(20), @Otp)) -- encrypted OTP (never store plaintext)
                );
                SELECT @OtpVerificationId = otp_id FROM @InsertedIds;
                SET @HttpStatusCode = 200;  -- OK
                SET @ErrorMsg       = 'OTP shared successfully.';
            END
            IF @HttpStatusCode = 200
                COMMIT TRANSACTION;
            ELSE
                ROLLBACK TRANSACTION;
        END
        ---------------------------------------------------------------------
        -- 8. Build the encrypted OTP reference key (only on success)
        ---------------------------------------------------------------------
        IF @HttpStatusCode = 200 AND @Otp IS NOT NULL AND @OtpVerificationId IS NOT NULL
        BEGIN
            SET @OtpKeyBin = EncryptByPassPhrase(@PassPhrase, CONVERT(VARCHAR(20), @OtpVerificationId));
            SET @OtpKeyB64 = CAST(N'' AS XML).value('xs:base64Binary(sql:variable("@OtpKeyBin"))', 'VARCHAR(MAX)');
        END
    END TRY
    BEGIN CATCH
        -- Always roll back any transaction left open by the failure point,
        -- then surface a clean, uniform 500 response instead of letting
        -- the raw SQL error propagate to the caller.
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @HttpStatusCode = 500;  -- Internal Server Error
        SET @ErrorMsg       = 'An unexpected error occurred while processing the request: ' + ERROR_MESSAGE();
        SET @Otp             = NULL;
        SET @OtpVerificationId = NULL;
        SET @OtpKeyB64        = NULL;
    END CATCH
    ---------------------------------------------------------------------------
    -- 9. Single, uniform JSON response for every branch (success or error).
    ---------------------------------------------------------------------------
    SELECT (
        SELECT
            @HttpStatusCode                                                 AS Status,
            CASE WHEN @HttpStatusCode = 200 THEN CAST(1 AS BIT)
                 ELSE CAST(0 AS BIT) END                                    AS Success,
            CASE WHEN @HttpStatusCode = 200 AND @Otp IS NOT NULL
                 THEN @Otp ELSE NULL END                                    AS OTP,
            @ErrorMsg                                                       AS Message,
            @OtpKeyB64                                                      AS OtpKey,
            @Identifier as identifier,
            @OtpType as OTPType
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    ) AS Result;
END
GO
