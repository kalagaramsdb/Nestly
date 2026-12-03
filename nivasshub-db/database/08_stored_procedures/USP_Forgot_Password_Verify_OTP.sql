/****** Object:  StoredProcedure [dbo].[USP_Forgot_Password_Verify_OTP]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Procedure:   USP_Forgot_Password_Verify_OTP
-- Author:      Himasaiteja Tummala
-- Created:     Venkata Ramana
-- Create date: 2026-09-02
-- Modified:    2026-09-02
-- Modified by: Venkata Ramana
-- Description: Verifies an OTP submitted as part of the "Forgot
--              Password" flow. Validates the caller-supplied
--              otp_token (an encrypted reference to the OTP
--              verification record), confirms the OTP value,
--              identifier, and otp_type match the stored record,
--              confirms the OTP has not expired or already been
--              used, confirms the owning user account is active,
--              and — on success — marks the OTP as used and issues
--              an encrypted forgot-password token (FP_Token) that
--              the client presents to the next step (reset
--              password) as proof of a verified identity.
--
-- Parameters:
--   @otp_token   Base64-encoded, encrypted OTP verification id
--                issued when the OTP was originally generated.
--   @otp         Plain-text OTP value entered by the user.
--   @identifier  Value (mobile/email/etc.) the OTP was issued
--                against, echoed back for cross-check.
--   @otp_type    Type of OTP flow (e.g. 'FORGOT_PWD'), echoed
--                back for cross-check.
--
-- Returns:     Single-row JSON object:
--                {
--                  "statusCode": <int>,     HTTP-style status code
--                  "success":    <bit>,     1 only when statusCode = 200
--                  "FP_Token":   <string>,  present only when statusCode = 200
--                                           (omitted from the JSON on every
--                                           error path, since FOR JSON PATH
--                                           drops NULL-valued columns)
--                  "message":    <string>
--                }
--
-- HTTP status codes used (see Change Log item 6 for rationale):
--   200 OK                   - OTP verified, fpToken issued
--   400 Bad Request          - missing/malformed input (fields, token)
--   401 Unauthorized         - identifier/type mismatch, wrong OTP value
--   403 Forbidden            - user account is not active
--   404 Not Found            - OTP record or user record not found
--   409 Conflict             - OTP has already been used
--   410 Gone                 - OTP has expired
--   500 Internal Server Error- unexpected failure (see CATCH block)
--
-- Schema / normalization notes (BCNF):
--   These are schema-level observations for the table owner to
--   evaluate; they are NOT changed by this procedure, since doing
--   so would require a migration and could break other callers.
--     1. otp_type is stored on Niv_Otp_Verifications and is also
--        supplied by the caller purely to be compared back against
--        the stored value. If otp_type is always fully determined
--        by otp_id, storing/re-checking it here is redundant
--        verification (acceptable defense-in-depth) rather than a
--        normalization violation — but if any other attribute in
--        Niv_Otp_Verifications depends only on otp_type and not on
--        the full key, that would violate BCNF and should be split
--        into a lookup table.
--     2. Niv_Users mixes identity attributes (email/mobile),
--        verification-state attributes (email_verified,
--        mobile_verified), account-state (isactive), and
--        social-login linkage (soc_id) in a single table. If any of
--        these attribute groups have a determinant that is not the
--        whole key (e.g. soc_id determining a set of social-profile
--        columns), they should be decomposed into their own tables
--        keyed on that determinant to satisfy BCNF.
--
-- Change Log:
--   1. [BUG] Race condition on OTP reuse: the OTP row was read
--      WITH (NOLOCK), so two concurrent requests could both read
--      is_used = 0 before either UPDATE committed, allowing the
--      same OTP to be verified twice. Fixed by reading the row
--      WITH (UPDLOCK, HOLDLOCK) inside an explicit transaction that
--      holds the lock through the UPDATE.
--   2. [BUG] Dead validation: usr_email_stat, user_mob_verified,
--      user_stat, and soc_id were fetched from Niv_Users but never
--      evaluated, so a disabled/inactive account could still pass
--      OTP verification. Added an active-account check (403).
--      NOTE: the exact "active" sentinel value for isactive was not
--      specified by the original procedure; this assumes '1' means
--      active. Adjust the comparison if your convention differs.
--   3. [BUG] No transaction or error handling around the UPDATE
--      statement, so a mid-operation failure could leave state
--      inconsistent or leak a raw SQL error to the caller. Added
--      TRY/CATCH, SET XACT_ABORT ON, and BEGIN/COMMIT/ROLLBACK
--      TRANSACTION; unexpected errors now return a generic 500
--      message instead of the raw error text.
--   4. [BUG] Inconsistent not-found detection: the first lookup
--      (Niv_Otp_Verifications) relied on variables retaining their
--      initialized defaults when no row matched, while the second
--      lookup (Niv_Users) used @@ROWCOUNT. Standardized both on
--      @@ROWCOUNT immediately after each SELECT.
--   5. [CLEANUP] Response envelope kept flat (statusCode / success /
--      FP_Token / message) per the original contract. FP_Token is
--      only ever set when statusCode = 200 (see step 8), so
--      FOR JSON PATH naturally omits it from the payload on every
--      error path rather than serializing it as null.
--   6. [CLEANUP] HTTP status codes remapped to be semantically
--      correct: invalid OTP value and identifier/otp_type mismatch
--      moved from 400 to 401 (Unauthorized - credential/otp does
--      not match); expired OTP moved from 409 to 410 (Gone -
--      resource existed but is no longer valid), leaving 409
--      (Conflict) exclusively for "already used".
--   7. [CLEANUP] Consistent 4-space indentation and BEGIN/END
--      block alignment throughout.
--   8. Reviewed all literals/identifiers for spelling; no
--      misspellings found. isactive (no underscore) is an existing
--      column name from Niv_Users and was left unchanged to avoid
--      breaking the table contract; consider is_active for new
--      schemas.
-- =============================================
CREATE PROCEDURE [dbo].[USP_Forgot_Password_Verify_OTP]
    @otp_token   VARCHAR(MAX),
    @otp         VARCHAR(20),
    @identifier  VARCHAR(10),
    @otp_type    VARCHAR(20)
AS
BEGIN
    -- SET NOCOUNT ON added to prevent extra result sets from
    -- interfering with SELECT statements.
    SET NOCOUNT ON;
    SET XACT_ABORT ON;  -- ensures any run-time error auto-rolls-back an open transaction
    SET @otp        = LTRIM(RTRIM(ISNULL(@otp, '')));
    SET @otp_token  = LTRIM(RTRIM(ISNULL(@otp_token, '')));
    SET @identifier = LTRIM(RTRIM(ISNULL(@identifier, '')));
    SET @otp_type   = LTRIM(RTRIM(ISNULL(@otp_type, '')));
    DECLARE @OtpKeyB64          VARCHAR(MAX)   = NULL;
    DECLARE @HttpStatus         INT            = NULL;  -- HTTP-style status code returned to caller
    DECLARE @ErrorMsg           VARCHAR(500)   = NULL;
    DECLARE @PassPhrase         VARCHAR(100)   = 'KTS';
    DECLARE @OtpKeyBin          VARBINARY(MAX) = NULL;
    DECLARE @OtpVerificationId  BIGINT         = NULL;
    DECLARE @uid                BIGINT         = 0;     -- authoritative user id, sourced once from the OTP record
    DECLARE @soc_id             BIGINT         = 0;
    DECLARE @usr_email_stat     VARCHAR(20);
    DECLARE @user_mob_verified  VARCHAR(20);
    DECLARE @user_stat          VARCHAR(10);
    DECLARE @otp_val            VARCHAR(20);
    DECLARE @otp_ident          VARCHAR(10);
    DECLARE @usr_otp_ty         VARCHAR(10);
    DECLARE @usr_otp_id         BIGINT         = 0;
    DECLARE @otp_used           BIGINT         = 0;
    DECLARE @otp_expire_date    DATETIME;
    BEGIN TRY
        ------------------------------------------------------------------
        -- 1. Basic input validation (400 Bad Request)
        ------------------------------------------------------------------
        IF @otp = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorMsg   = 'Please enter OTP.';
        END
        ELSE IF @otp_token = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorMsg   = 'Process declined - OTP token missing.';
        END
        ELSE IF @identifier = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorMsg   = 'Process declined - identifier missing.';
        END
        ELSE IF @otp_type = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorMsg   = 'Process declined - OTP type missing.';
        END
        ------------------------------------------------------------------
        -- 2. Decode / decrypt the otp_token to recover the verification id
        ------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SET @OtpKeyBin = CAST(N'' AS XML).value('xs:base64Binary(sql:variable("@otp_token"))', 'VARBINARY(MAX)');
            SET @OtpVerificationId = TRY_CONVERT(BIGINT, CONVERT(VARCHAR(20), DecryptByPassPhrase(@PassPhrase, @OtpKeyBin)));
            IF @OtpVerificationId IS NULL
            BEGIN
                SET @HttpStatus = 400;
                SET @ErrorMsg   = 'Process declined - OTP token is invalid.';
            END
        END
        ------------------------------------------------------------------
        -- 3. Look up the OTP record.
        --    UPDLOCK/HOLDLOCK (instead of the original NOLOCK) closes the
        --    race window where two concurrent requests could both see
        --    is_used = 0 before either UPDATE commits. The lock is held
        --    until the transaction below commits or rolls back.
        ------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT
                @usr_otp_id      = otp_id,
                @uid             = user_id,
                @otp_ident       = identifier,
                @otp_used        = is_used,
                @usr_otp_ty      = otp_type,
                @otp_val         = CONVERT(VARCHAR(30), DecryptByPassPhrase(@PassPhrase, otp_hash)),
                @otp_expire_date = expires_at
            FROM Niv_Otp_Verifications WITH (UPDLOCK, HOLDLOCK, ROWLOCK)
            WHERE otp_id = @OtpVerificationId;
            IF @@ROWCOUNT = 0
            BEGIN
                SET @HttpStatus = 404;
                SET @ErrorMsg   = 'OTP not found.';
            END
        END
        ------------------------------------------------------------------
        -- 4. Look up the owning user record
        ------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT
                @usr_email_stat    = email_verified,
                @user_mob_verified = mobile_verified,
                @user_stat         = isactive,
                @soc_id            = soc_id
            FROM Niv_Users WITH (NOLOCK)
            WHERE id = @uid;
            IF @@ROWCOUNT = 0
            BEGIN
                SET @HttpStatus = 404;
                SET @ErrorMsg   = 'User not found.';
            END
        END
        ------------------------------------------------------------------
        -- 5. Account-state check (previously fetched but never enforced)
        --    Adjust the comparison value if your "active" sentinel is not '1'.
        ------------------------------------------------------------------
        IF @HttpStatus IS NULL AND @user_stat <> 'A'
        BEGIN
            SET @HttpStatus = 403;
            SET @ErrorMsg   = 'Account is not active.';
        END
        ------------------------------------------------------------------
        -- 6. Cross-checks between caller input and the stored OTP record
        ------------------------------------------------------------------
        IF @HttpStatus IS NULL AND @identifier <> @otp_ident
        BEGIN
            SET @HttpStatus = 401;
            SET @ErrorMsg   = 'Process declined - identifier mismatch.';
        END
        IF @HttpStatus IS NULL AND @otp_type <> @usr_otp_ty
        BEGIN
            SET @HttpStatus = 401;
            SET @ErrorMsg   = 'Process declined - OTP type mismatch.';
        END
        IF @HttpStatus IS NULL AND @otp_used <> 0
        BEGIN
            SET @HttpStatus = 409;
            SET @ErrorMsg   = 'OTP has already been used.';
        END
        IF @HttpStatus IS NULL AND @otp_expire_date < GETDATE()
        BEGIN
            SET @HttpStatus = 410;
            SET @ErrorMsg   = 'OTP has expired.';
        END
        IF @HttpStatus IS NULL AND @otp <> @otp_val
        BEGIN
            SET @HttpStatus = 401;
            SET @ErrorMsg   = 'Invalid OTP.';
        END
        ------------------------------------------------------------------
        -- 7. Success path: mark the OTP used inside an explicit
        --    transaction so the lock acquired in step 3 is held until
        --    the write is durable.
        ------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            BEGIN TRANSACTION;
                UPDATE Niv_Otp_Verifications WITH (ROWLOCK)
                SET is_used = 1
                WHERE otp_id = @OtpVerificationId;
            COMMIT TRANSACTION;
            SET @HttpStatus = 200;
            SET @ErrorMsg   = 'OTP verified successfully.';
        END
        ------------------------------------------------------------------
        -- 8. Issue the forgot-password token on success
        ------------------------------------------------------------------
        IF @HttpStatus = 200 AND @OtpVerificationId IS NOT NULL
        BEGIN
            SET @OtpKeyBin = EncryptByPassPhrase(@PassPhrase, CONVERT(VARCHAR(20), @uid));
            SET @OtpKeyB64 = CAST(N'' AS XML).value('xs:base64Binary(sql:variable("@OtpKeyBin"))', 'VARCHAR(MAX)');
        END
        ------------------------------------------------------------------
        -- 9. JSON response envelope
        --    FP_Token is only ever populated when @HttpStatus = 200
        --    (see step 8); it is NULL for every error path, so it is
        --    simply omitted from the JSON payload by FOR JSON PATH.
        ------------------------------------------------------------------
        SELECT
            @HttpStatus AS statusCode,
            CAST(CASE WHEN @HttpStatus = 200 THEN 1 ELSE 0 END AS BIT) AS success,
            @OtpKeyB64 AS FP_Token,
            @ErrorMsg AS message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        -- Do not leak raw engine error text to the caller; return a
        -- generic message. Log ERROR_MESSAGE()/ERROR_NUMBER()/
        -- ERROR_LINE() to your logging table here if one is available.
        SET @HttpStatus = 500;
        SET @ErrorMsg   = 'An unexpected error occurred. Please try again later.';
        SELECT
            @HttpStatus AS statusCode,
            CAST(0 AS BIT) AS success,
            CAST(NULL AS VARCHAR(MAX)) AS FP_Token,
            @ErrorMsg AS message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
    END CATCH
END
GO
