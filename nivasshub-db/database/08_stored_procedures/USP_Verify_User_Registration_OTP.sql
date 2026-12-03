/****** Object:  StoredProcedure [dbo].[USP_Verify_User_Registration_OTP]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================================================
-- Author         : Himasaiteja Tummala
-- Created        : Himasaiteja Tummala
-- Create date    : 22-Sep-2026
-- Modified By    : Venkata Ramana
-- Modified date  : 25-Sep-2026
-- Description    : Verifies a user-submitted OTP (One-Time Password) against
--                   the latest OTP record for the supplied user/identifier/
--                   type. Decrypts the incoming encrypted registration token
--                   (encrypted using passphrase 'KTS'); the submitted OTP is
--                   taken and compared as plain text (no encryption on the
--                   input side). Validates business rules (record exists,
--                   not already used, not expired, attempts within limit),
--                   compares the submitted OTP against the stored value, and
--                   marks the record used on a match. On a mismatch,
--                   increments the attempt counter and locks the record once
--                   the maximum attempt count is reached. Returns a JSON
--                   response in a standard HTTP-style envelope.
--
-- Parameters     : @UID_Enc      - Encrypted registration token (VARCHAR,
--                                   URL-safe base64; decrypted server-side)
--                   @OTP          - Plain-text OTP submitted by the user
--                   @Identifier   - OTP channel: 'M' = Mobile OTP,
--                                   'E' = Email OTP
--                   @OTPType      - otp_type to match, default 'UR'
--                   @MaxAttempts  - Max allowed verification attempts,
--                                   default 5
--                   @ipadd        - Caller IP address (audit/validation)
--                   @useragent    - Caller user agent (audit/validation)
--
-- Returns        : @ResponseJSON OUTPUT (NVARCHAR(MAX)), shaped as a
--                   standard REST-style response envelope:
--                   {
--                     "success"    : true | false,
--                     "statusCode" : <numeric HTTP status code>,
--                     "status"     : "<HTTP reason phrase>",
--                     "errorCode"  : "<machine-readable outcome code>",
--                     "message"    : "<human readable message>",
--                     "data"       : { "verified": true, "mobileVerified": bool,
--                                       "emailVerified": bool,
--                                       "accountActivated": bool,
--                                       "sessionToken": "<new token>",
--                                       "nextStep": "<UVO|UKYC>" }
--                                    | { "attemptsRemaining": <int> }
--                                    | null,
--                     "timestamp"  : "<UTC ISO-8601 timestamp, e.g.
--                                     2026-09-25T12:14:36.123Z>"
--                   }
--
--                   HTTP status codes used:
--                     200 OK                    - OTP verified successfully
--                     400 Bad Request            - Missing/invalid input, bad decrypt
--                     401 Unauthorized            - OTP does not match (attempts remain)
--                     404 Not Found               - No matching OTP record
--                     409 Conflict                - OTP already used/verified
--                     410 Gone                    - OTP has expired
--                     429 Too Many Requests       - Max verification attempts exceeded
--                     500 Internal Server Error   - Unhandled exception
--
-- Security Note  : The OTP is handled as plain text end-to-end, per current
--                   requirements, and is never logged. This procedure must
--                   only ever be called from a trusted server-side layer.
-- -----------------------------------------------------------------------------
-- Change Log
-- -----------------------------------------------------------------------------
-- Date          Author            Description
-- -----------------------------------------------------------------------------
-- 22-Sep-2026   Venkata Ramana    Initial version.
-- 22-Sep-2026   Venkata Ramana    OTP input is now plain text (no
--                                 DECRYPTBYPASSPHRASE); compared directly
--                                 against the plain value stored in
--                                 otp_hash. Added @Identifier input to
--                                 select the OTP channel: 'M' = Mobile,
--                                 'E' = Email.
-- 23-Sep-2026   Venkata Ramana    Bug fixes and code normalization:
--                                   1) Fixed incorrect success message on the
--                                      Email ('E') branch that wrongly read
--                                      "Mobile activated" (copy/paste error)
--                                      - now correctly reads "Email activated".
--                                   2) Removed unnecessary/incorrect base64-XML
--                                      round trip on @UID_Enc before decryption
--                                      (@UID_Enc is already VARBINARY(MAX); the
--                                      xs:base64Binary conversion could corrupt
--                                      or fail to decrypt a valid value). The
--                                      parameter is now passed directly to
--                                      DecryptByPassPhrase.
--                                   3) Removed unused @OtpKeyBin variable.
--                                   4) Hoisted the repeated soc_id sub-query
--                                      (previously run three times) into a
--                                      single @SocId variable for consistency
--                                      and efficiency.
--                                   5) Standardized the response envelope to
--                                      include a plain-English HTTP reason
--                                      phrase (@StatusText) and a boolean
--                                      @Success flag alongside the numeric
--                                      status code, per common REST API
--                                      conventions.
--                                   6) Normalized indentation and formatting
--                                      throughout (consistent 4-space blocks,
--                                      consistent BEGIN/END bracing, consistent
--                                      casing on keywords).
--                                   7) Corrected minor wording/spelling
--                                      throughout inline comments.
-- 23-Sep-2026   Venkata Ramana    Response envelope updated to industry
--                                 standard:
--                                   1) Added a UTC ISO-8601 "timestamp" field
--                                      (@Timestamp) to every response, so
--                                      callers/logs can trace exactly when a
--                                      response was generated - standard
--                                      practice for REST API envelopes.
--                                   2) Reordered JSON keys so "success" leads
--                                      the envelope (success, statusCode,
--                                      status, message, data, timestamp),
--                                      matching common REST API conventions
--                                      where the boolean outcome is the first
--                                      thing a caller checks.
--                                   3) Final pass for spelling/wording
--                                      consistency across all comments and
--                                      user-facing messages.
-- 23-Sep-2026   Venkata Ramana    Bug fix: a 200 response's "data" object
--                                 was hardcoded to { "verified": true } in
--                                 every case, so a mobile-only verification,
--                                 an email-only verification, and a full
--                                 account activation were indistinguishable
--                                 to the caller. mobile_verified/
--                                 email_verified are now read back from
--                                 dbo.Niv_Users after the update and returned
--                                 as mobileVerified / emailVerified /
--                                 accountActivated alongside verified, so
--                                 "data" reflects the record's real state.
-- 23-Sep-2026   Venkata Ramana    Finalized the three 200-response messages
--                                 to specific, per-outcome business copy
--                                 (still paired with the structured
--                                 mobileVerified / emailVerified /
--                                 accountActivated data fields so the
--                                 outcome is also machine-readable, not just
--                                 conveyed via message text).
-- 25-Sep-2026   Venkata Ramana    Bug fixes, standardization and cleanup:
--                                   1) Fixed a mislabeled response field: the
--                                      200 "data" object returned the newly
--                                      issued registration/session token
--                                      under the key "UserID", which is
--                                      misleading (it is not the user's ID).
--                                      Renamed to "sessionToken", and added a
--                                      "nextStep" field ("UVO"/"UKYC") so
--                                      callers know which step the token is
--                                      valid for without parsing message text.
--                                   2) Added a machine-readable "errorCode"
--                                      field (e.g. OTP_VERIFIED, OTP_EXPIRED,
--                                      OTP_ALREADY_USED, OTP_MISMATCH,
--                                      MAX_ATTEMPTS_EXCEEDED, OTP_NOT_FOUND,
--                                      INVALID_USER, VALIDATION_ERROR,
--                                      INTERNAL_ERROR) alongside the existing
--                                      numeric statusCode/status/message, per
--                                      common REST API error-envelope
--                                      conventions - lets callers branch on a
--                                      stable code instead of parsing
--                                      free-text messages.
--                                   3) Corrected misspelled/unclear
--                                      user-facing messages: the @ipadd and
--                                      @useragent null checks previously both
--                                      returned the same misspelled
--                                      "Process Declained!" message; these
--                                      now return distinct, correctly spelled
--                                      messages ("Client IP address is
--                                      required." / "User agent is
--                                      required.").
--                                   4) Removed the unused @SocId variable and
--                                      its sub-query - it was read back from
--                                      dbo.Niv_Users but never referenced
--                                      anywhere in the response or logic.
--                                   5) De-duplicated the 'M' vs 'E' token
--                                      re-issue logic: both branches ran the
--                                      identical UPDATE dbo.NIV_User_
--                                      Registration_Token statement and only
--                                      differed in the outcome message; this
--                                      is now a single block with the message
--                                      selected by @Identifier, reducing
--                                      duplicated SQL and the risk of the two
--                                      branches drifting apart again.
--                                   6) Removed dead/commented-out
--                                      "SELECT @ResponseJSON AS ResponseJson"
--                                      leftover line at the end of the
--                                      procedure; the OUTPUT parameter is the
--                                      supported contract.
--                                   7) Re-verified and kept all HTTP status
--                                      codes/reason phrases as standard,
--                                      correctly-paired values (400 Bad
--                                      Request, 401 Unauthorized, 404 Not
--                                      Found, 409 Conflict, 410 Gone, 429 Too
--                                      Many Requests, 500 Internal Server
--                                      Error, 200 OK).
--                                   8) Re-indented the full procedure body to
--                                      a single consistent 4-space style with
--                                      aligned BEGIN/END blocks.
-- =============================================================================
CREATE PROCEDURE [dbo].[USP_Verify_User_Registration_OTP]
(
    @UID_Enc         VARCHAR(MAX),
    @OTP             VARCHAR(20),
    @Identifier      VARCHAR(10),
    @OTPType         VARCHAR(50)   = 'UR',
    @MaxAttempts     INT           = 5,
    @ipadd           VARCHAR(MAX),
    @useragent       VARCHAR(MAX),
    @ResponseJSON    NVARCHAR(MAX) OUTPUT
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    -- ---------------------------------------------------------------------
    -- Local variable declarations
    -- ---------------------------------------------------------------------
    DECLARE @PassPhrase        VARCHAR(50) = 'KTS';
    DECLARE @DecryptedUID      BIGINT;
    DECLARE @StoredOtp         VARCHAR(20);
    DECLARE @token              VARCHAR(MAX) = NULL;
    DECLARE @OtpId             BIGINT;
    DECLARE @StoredOtpHash     VARBINARY(MAX);
    DECLARE @IsUsed            BIGINT;
    DECLARE @Attempts          BIGINT;
    DECLARE @ExpiresAt         DATETIME;
    DECLARE @AttemptsRemaining INT;
    DECLARE @StatusCode        INT;
    DECLARE @StatusText        VARCHAR(30);   -- HTTP reason phrase, e.g. 'OK', 'Bad Request'
    DECLARE @ErrorCode         VARCHAR(40);   -- Machine-readable outcome code
    DECLARE @Success           BIT           = 0;
    DECLARE @Message           VARCHAR(200);
    DECLARE @Verified          BIT           = 0;
    DECLARE @Timestamp         VARCHAR(33);   -- UTC ISO-8601, e.g. 2026-09-25T12:14:36.123Z
    -- Actual post-update verification state, reflected in the "data" object
    -- of a 200 response instead of a single hardcoded verified:true flag.
    DECLARE @MobileVerified    BIT           = 0;
    DECLARE @EmailVerified     BIT           = 0;
    DECLARE @AccountActivated  BIT           = 0;
    DECLARE @NextStep          VARCHAR(10)   = NULL;
    -- Captured once, up front, so every response (success, business-rule
    -- rejection, or unhandled exception) is stamped with the time the
    -- procedure actually ran.
    SET @Timestamp = CONVERT(VARCHAR(33), GETUTCDATE(), 126) + 'Z';
    --SET @UID_Enc   = REPLACE(REPLACE(REPLACE(@UID_Enc, ' ', '+'), '-', '+'), '_', '/');
    -- Default/fallback response; overwritten as execution proceeds
    SET @StatusCode = 500;
    SET @StatusText = 'Internal Server Error';
    SET @ErrorCode  = 'INTERNAL_ERROR';
    SET @Success    = 0;
    SET @Message    = 'Unexpected error.';
    BEGIN TRY
        -- -------------------------------------------------------------
        -- 1. Basic input validation                             (400)
        -- -------------------------------------------------------------
        IF @UID_Enc IS NULL
        BEGIN
            SET @StatusCode = 400;
            SET @StatusText = 'Bad Request';
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @Success    = 0;
            SET @Message    = 'Registration token is required.';
            GOTO BuildResponse;
        END
        IF @ipadd IS NULL
        BEGIN
            SET @StatusCode = 400;
            SET @StatusText = 'Bad Request';
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @Success    = 0;
            SET @Message    = 'Client IP address is required.';
            GOTO BuildResponse;
        END
        IF @useragent IS NULL
        BEGIN
            SET @StatusCode = 400;
            SET @StatusText = 'Bad Request';
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @Success    = 0;
            SET @Message    = 'User agent is required.';
            GOTO BuildResponse;
        END
        IF @OTP IS NULL OR LEN(LTRIM(RTRIM(@OTP))) = 0
        BEGIN
            SET @StatusCode = 400;
            SET @StatusText = 'Bad Request';
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @Success    = 0;
            SET @Message    = 'OTP is required.';
            GOTO BuildResponse;
        END
        IF @OTP LIKE '%[^0-9]%'
        BEGIN
            SET @StatusCode = 400;
            SET @StatusText = 'Bad Request';
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @Success    = 0;
            SET @Message    = 'Submitted OTP is not a valid numeric value.';
            GOTO BuildResponse;
        END
        IF @Identifier IS NULL OR @Identifier NOT IN ('M', 'E')
        BEGIN
            SET @StatusCode = 400;
            SET @StatusText = 'Bad Request';
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @Success    = 0;
            SET @Message    = 'Identifier is required and must be ''M'' (Mobile) or ''E'' (Email).';
            GOTO BuildResponse;
        END
        -- -------------------------------------------------------------
        -- 2. Decrypt inbound registration token                  (400)
        --    @UID_Enc is compared, in decrypted form, against every
        --    stored session_token so the corresponding uid can be
        --    resolved. TRY_CONVERT-safe by construction: a non-matching
        --    or malformed value simply yields no row, handled below as
        --    a 400 instead of an unhandled exception.
        -- -------------------------------------------------------------
        SELECT @DecryptedUID = uid
        FROM   dbo.NIV_User_Registration_Token WITH (NOLOCK)
        WHERE  CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, session_token)) = @UID_Enc;
        IF @DecryptedUID IS NULL
        BEGIN
            SET @StatusCode = 400;
            SET @StatusText = 'Bad Request';
            SET @ErrorCode  = 'INVALID_USER';
            SET @Success    = 0;
            SET @Message    = 'Invalid user.';
            GOTO BuildResponse;
        END
        -- -------------------------------------------------------------
        -- 3. Locate the latest OTP record for this user/identifier/type
        --                                                          (404)
        -- -------------------------------------------------------------
        SELECT TOP (1)
            @OtpId         = otp_id,
            @StoredOtpHash = otp_hash,
            @IsUsed        = is_used,
            @Attempts      = attempts,
            @ExpiresAt     = expires_at
        FROM   dbo.Niv_Otp_Verifications
        WHERE  user_id    = @DecryptedUID
           AND identifier = @Identifier
           AND otp_type   = @OTPType
        ORDER BY created_on DESC;
        IF @OtpId IS NULL
        BEGIN
            SET @StatusCode = 404;
            SET @StatusText = 'Not Found';
            SET @ErrorCode  = 'OTP_NOT_FOUND';
            SET @Success    = 0;
            SET @Message    = 'No OTP record found for this user/identifier/type.';
            GOTO BuildResponse;
        END
        -- -------------------------------------------------------------
        -- 4. Business rule validations                (409 / 410 / 429)
        -- -------------------------------------------------------------
        IF @IsUsed = 1
        BEGIN
            SET @StatusCode = 409;
            SET @StatusText = 'Conflict';
            SET @ErrorCode  = 'OTP_ALREADY_USED';
            SET @Success    = 0;
            SET @Message    = 'OTP already used/verified. Please request a new OTP.';
            GOTO BuildResponse;
        END
        IF @ExpiresAt IS NOT NULL AND @ExpiresAt < GETDATE()
        BEGIN
            SET @StatusCode = 410;
            SET @StatusText = 'Gone';
            SET @ErrorCode  = 'OTP_EXPIRED';
            SET @Success    = 0;
            SET @Message    = 'OTP has expired. Please request a new OTP.';
            GOTO BuildResponse;
        END
        IF @Attempts >= @MaxAttempts
        BEGIN
            SET @StatusCode = 429;
            SET @StatusText = 'Too Many Requests';
            SET @ErrorCode  = 'MAX_ATTEMPTS_EXCEEDED';
            SET @Success    = 0;
            SET @Message    = 'Maximum verification attempts exceeded. Please request a new OTP.';
            GOTO BuildResponse;
        END
        -- -------------------------------------------------------------
        -- 5. Compare submitted OTP against the stored plain value
        -- -------------------------------------------------------------
        SET @StoredOtp = CONVERT(VARCHAR(20), DECRYPTBYPASSPHRASE(@PassPhrase, @StoredOtpHash));
        SET @Verified  = CASE WHEN @StoredOtp = @OTP THEN 1 ELSE 0 END;
        BEGIN TRANSACTION;
            IF @Verified = 1
            BEGIN
                UPDATE dbo.Niv_Otp_Verifications
                SET    is_used = 1
                WHERE  otp_id  = @OtpId;
                IF @Identifier = 'M'
                BEGIN
                    UPDATE dbo.Niv_Users WITH (ROWLOCK)
                    SET    mobile_verified = 'Y'
                    WHERE  id = @DecryptedUID;
                END
                ELSE IF @Identifier = 'E'
                BEGIN
                    UPDATE dbo.Niv_Users WITH (ROWLOCK)
                    SET    email_verified = 'Y'
                    WHERE  id = @DecryptedUID;
                END
                -- Issue a fresh registration token for the next step (UVO)
                -- and set the per-channel success message. The 'M' and 'E'
                -- branches previously duplicated this UPDATE in full; they
                -- now share one block and differ only by message text.
                SET @token = 'NIV_UR_' + CONVERT(VARCHAR(20), @DecryptedUID) + '_'
                   + FORMAT(GETDATE(), 'yyyyMMddHHmmssffffff');
                UPDATE dbo.NIV_User_Registration_Token WITH (ROWLOCK)
                SET    session_token = ENCRYPTBYPASSPHRASE(@PassPhrase, @token),
                       current_step  = 'UVO',
                       updated_on    = GETDATE(),
                       expires_at    = DATEADD(DAY, 10, GETDATE()),
                       ip_address = @ipadd,
                       user_agent = @useragent
                WHERE  uid = @DecryptedUID;
                SET @NextStep = 'UVO';
                SET @Message  = CASE
                                     WHEN @Identifier = 'M' THEN 'Mobile OTP verified successfully. The mobile number has been activated.'
                                     ELSE 'Email OTP verified successfully. The email address has been activated.'
                                 END;
                -- Read back the actual post-update state in a single pass -
                -- avoids re-running the same correlated sub-query multiple
                -- times, and lets the response reflect what is really true
                -- of the record rather than a value inferred purely from
                -- which branch just ran.
                SELECT
                    @MobileVerified = CASE WHEN mobile_verified = 'Y' THEN 1 ELSE 0 END,
                    @EmailVerified  = CASE WHEN email_verified  = 'Y' THEN 1 ELSE 0 END
                FROM   dbo.Niv_Users WITH (NOLOCK)
                WHERE  id = @DecryptedUID;
                IF @MobileVerified = 1 AND @EmailVerified = 1
                BEGIN
                    SET @token = 'NIV_UR_' + CONVERT(VARCHAR(20), @DecryptedUID) + '_'
                       + FORMAT(GETDATE(), 'yyyyMMddHHmmssffffff');
                    UPDATE dbo.NIV_User_Registration_Token WITH (ROWLOCK)
                    SET    session_token = ENCRYPTBYPASSPHRASE(@PassPhrase, @token),
                           current_step  = 'UKYC',
                           updated_on    = GETDATE(),
                           expires_at    = DATEADD(DAY, 10, GETDATE())
                    WHERE  uid = @DecryptedUID;
                    SET @AccountActivated = 1;
                    SET @NextStep         = 'UKYC';
                    SET @Message          = 'Mobile number and email address have been successfully verified. Please proceed to KYC.';
                END
                SET @StatusCode = 200;
                SET @StatusText = 'OK';
                SET @ErrorCode  = 'OTP_VERIFIED';
                SET @Success    = 1;
            END
            ELSE
            BEGIN
                SET @Attempts          = @Attempts + 1;
                SET @AttemptsRemaining = @MaxAttempts - @Attempts;
                UPDATE dbo.Niv_Otp_Verifications
                SET    attempts = @Attempts,
                       is_used  = CASE WHEN @Attempts >= @MaxAttempts THEN 1 ELSE is_used END
                WHERE  otp_id   = @OtpId;
                IF @AttemptsRemaining <= 0
                BEGIN
                    SET @StatusCode = 429;
                    SET @StatusText = 'Too Many Requests';
                    SET @ErrorCode  = 'MAX_ATTEMPTS_EXCEEDED';
                    SET @Success    = 0;
                    SET @Message    = 'Maximum verification attempts exceeded. Please request a new OTP.';
                END
                ELSE
                BEGIN
                    SET @StatusCode = 401;
                    SET @StatusText = 'Unauthorized';
                    SET @ErrorCode  = 'OTP_MISMATCH';
                    SET @Success    = 0;
                    SET @Message    = 'Invalid OTP. ' + CONVERT(VARCHAR(5), @AttemptsRemaining) + ' attempt(s) remaining.';
                END
            END
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        -- Roll back only when a transaction is actually open and
        -- salvageable (XACT_STATE() <> 0 covers both committable and
        -- doomed transactions).
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @StatusCode = 500;
        SET @StatusText = 'Internal Server Error';
        SET @ErrorCode  = 'INTERNAL_ERROR';
        SET @Success    = 0;
        SET @Message    = ERROR_MESSAGE();
    END CATCH
    -- ---------------------------------------------------------------------
    -- 6. Build and return the JSON response
    -- ---------------------------------------------------------------------
    BuildResponse:
    SET @ResponseJSON = (
        SELECT
            @Success    AS success,
            @StatusCode AS statusCode,
            @StatusText AS status,
            @ErrorCode  AS errorCode,
            @Message    AS message,
            JSON_QUERY(
                CASE
                    WHEN @StatusCode = 200 THEN
                        (SELECT
                            CONVERT(BIT, 1)   AS verified,
                            @MobileVerified   AS mobileVerified,
                            @EmailVerified    AS emailVerified,
                            @AccountActivated AS accountActivated,
                            @token            AS sessionToken,
                            @NextStep         AS nextStep
                         FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
                    WHEN @StatusCode = 401 THEN
                        (SELECT @AttemptsRemaining AS attemptsRemaining FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
                    ELSE NULL
                END
            ) AS [data],
            @Timestamp  AS timestamp
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
END
GO
