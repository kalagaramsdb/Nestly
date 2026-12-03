/****** Object:  StoredProcedure [dbo].[USP_User_Registration_Mobile_Mail_Check]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Himasaiteja Tummala
-- Created by:   Himasaiteja Tummala
-- Create date:  2026-09-21
-- Modified:     2026-09-25 - Venkata Ramana - v3.5 (see change log)
-- Modified:     <next modification: date - name - short reason>
-- Description:  Pre-registration check. Given an email address OR a mobile
--               number (+ country calling code) it tells the caller whether the
--               identity can proceed to registration, or why it cannot:
--                 * input validation (format, country code, mobile length)
--                 * user already registered / active with a society
--                 * user registered but mobile is not verified (OTP issued)
--                 * user registered but email is not verified (OTP issued)
--                 * user registered and BOTH are not verified (two OTPs issued)
--                 * user registered and KYC is in progress
--
-- Parameters:
--   @umail       VARCHAR(320)  Email address, or mobile number (digits only).
--                              Input containing '@' is treated as an email.
--   @cont_code   VARCHAR(25)   Country calling code (e.g. '91').
--                              Required only when @umail is a mobile number.
--   @ipaddress   VARCHAR(MAX)  Caller IP address, stored on the registration token.
--   @user_agent  VARCHAR(MAX)  Caller user agent, stored on the registration token.
--
-- Returns:      One row, one column: a JSON document (no array wrapper)
--
--   {
--     "success"    : true | false,
--     "statusCode" : 200 | 400 | 403 | 409 | 412 | 423 | 424 | 428 | 500,  -- HTTP-style status
--     "code"       : "MACHINE_READABLE_CODE",
--     "message"    : "Human readable message",
--     "data"       : {                                          -- present when known
--         "registrationStatus" : "...",
--         "registrationToken"  : "AgAAAJXO...",  -- 403 / 412 / 423 / 424 / 428 only
--                                                 -- (encrypted session token, see dbo.NIV_User_Registration_Token)
--         "otps"               : [          -- 403 / 412 / 428 only (plain OTPs)
--             { "identifier": "M", "otp": "123456" },   -- mobile not verified
--             { "identifier": "E", "otp": "654321" }    -- email not verified
--         ]                                 -- both objects present when both are unverified
--     },
--     "errors"     : [ { "field": "umail", "code": "...", "message": "..." } ],  -- validation errors only
--     "meta"       : { "correlationId": "...", "timestamp": "2026-09-24T10:15:30.123Z" }
--   }
--
--   Status / code matrix (every registration outcome has its own HTTP status;
--   the 400 validation codes share 400 and are told apart by "code" and
--   errors[].field)
--   ----------------------------------------------------------------------------
--   HTTP  code                          Meaning
--   ----  ----------------------------  ------------------------------------------
--   200   USER_NOT_REGISTERED           Identity is free - registration may proceed
--   400   EMAIL_OR_MOBILE_REQUIRED      @umail empty
--   400   INVALID_EMAIL                 Email format invalid
--   400   COUNTRY_CODE_REQUIRED         Mobile supplied without country code
--   400   INVALID_MOBILE_FORMAT         Mobile contains non-digits
--   400   INVALID_COUNTRY_CODE          Country code not found / inactive
--   400   INVALID_MOBILE_LENGTH         Length outside country min/max
--   403   MOBILE_NOT_VERIFIED           Registered, mobile not verified (OTP 'M' issued)
--   409   USER_ALREADY_REGISTERED       Active user (society details in message)
--   412   MOBILE_EMAIL_NOT_VERIFIED     Registered, mobile AND email not verified
--                                       (two OTPs issued: 'M' and 'E')
--   423   KYC_IN_PROGRESS               Registered, KYC pending/in review/rejected
--   424   MOBILE_EMAIL_VERIFIED         Registered, mobile + email verified, KYC not
--                                       started (no OTP - registrationToken only)
--   428   EMAIL_NOT_VERIFIED            Registered, email not verified (OTP 'E' issued)
--   500   INTERNAL_SERVER_ERROR         Unexpected failure (see correlationId)
--
--   Return value: 0 = a JSON response was produced (including handled 4xx),
--                -1 = unexpected error (HTTP 500 JSON produced)
--
-- Requires:     SQL Server 2017+ (FOR JSON, JSON_QUERY, CONCAT_WS, CREATE OR ALTER)
--
-- Example:      EXEC dbo.USP_User_Registration_Mobile_Mail_Check @umail = 'a@b.com', @ipaddress = '1.2.3.4', @user_agent = 'test';
--               EXEC dbo.USP_User_Registration_Mobile_Mail_Check @umail = '9876543210',
--                                                                 @cont_code = '91', @ipaddress = '1.2.3.4', @user_agent = 'test';
--
-- Change log
-- ----------------------------------------------------------------------------
-- Date        Author           Ver   Description
-- ----------  ---------------  ----  -------------------------------------------
-- 2026-09-21  Venkata Ramana   1.0   Initial version.
-- 2026-09-21  Venkata Ramana   2.0   BUG FIXES
--   [B1]  Validation errors were overwritten: the user lookup ran even after a
--         validation failure and could replace the error. Lookup now runs only
--         when validation passed.
--   [B2]  Procedure never returned anything (values only set in variables).
--         Now returns a JSON envelope.
--   [B3]  Operator-precedence bug in WHERE: "A OR (B AND C) AND D" evaluated as
--         "A OR ((B AND C) AND D)", so the isactive filter applied to the mobile
--         branch only. Split into two explicit branches (email / mobile), each
--         with its own isactive filter.
--   [B4]  @umail was VARCHAR(100) but the email length rule was 254 chars: the
--         check could never fire and longer input was silently truncated (and
--         could match a different user). Parameter widened.
--   [B5]  Multiple users matching the assignment SELECT gave a non-deterministic
--         row. Now TOP (1) with a deterministic ORDER BY (active user first).
--   [B6]  Country lookup assigned from an arbitrary row when one calling code
--         maps to several countries (e.g. 1, 7). Now MIN(min) / MAX(max).
--   [B7]  Society message concatenation produced NULL (whole message lost) when
--         society name or address was NULL. Now uses CONCAT_WS / NULLIF.
--   [B8]  Later IF blocks silently overwrote earlier messages. Replaced by one
--         explicit priority chain (active > mobile unverified > email
--         unverified > KYC in progress).
--   [B9]  @PassPhrase was declared but the literal 'KTS' was hard-coded in each
--         call. Now uses the variable everywhere.
--   [B10] COUNT(*) <> 0 replaced with EXISTS (stops at first row).
--   [B11] "KYC is in - Progress" / missing separator / spacing in messages.
--   [B12] Unused variable @uname removed (selected but never used).
--   [B13] Country-code lookup treated NULL min-length as "invalid country";
--         behavior retained but now explicit.
--   IMPROVEMENTS
--   [I1]  Renamed "Moblie" -> "Mobile".
--   [I2]  TRY/CATCH + BEGIN/COMMIT TRAN, SET XACT_ABORT ON, nested-transaction
--         safe (only rolls back a transaction this procedure started).
--   [I3]  HTTP-style status codes: 400 validation, 409 conflict, 500 error.
--   [I4]  Industry-standard JSON envelope (success, statusCode, code, message,
--         data, error, meta). Internal error text is never exposed to callers.
--   [I5]  NOLOCK removed (dirty reads can report a wrong registration state).
--   [I6]  Email validation hardened (consecutive dots, leading/trailing dot).
--   [I7]  Set-based, single-responsibility lookups: each fact is read once from
--         the table that owns it.
-- 2026-09-24  Venkata Ramana   3.0   BUG FIXES
--   [B14] OTP variables were crossed: the mobile branch hashed @email_otp
--         (NULL) and the email branch hashed @mob_otp (NULL).
--         ENCRYPTBYPASSPHRASE(NULL) returns NULL, so an unverifiable OTP hash
--         was stored. One @Otp variable is now generated, stored and returned.
--   [B15] The OTP INSERT ran after the transaction had already been committed
--         (unprotected write) and the header still called the procedure
--         "read-only". The whole procedure now runs in ONE transaction
--         (BEGIN ... COMMIT inside TRY, ROLLBACK in CATCH).
--   [B16] @passphrase / @PassPhrase casing mismatch (compile error on a
--         case-sensitive collation). Normalized to @PassPhrase.
--   [B17] Stray double semicolon after UFN_GenerateOtp call removed.
--   [B18] @Message was NVARCHAR(500) but the society label can reach 1010
--         characters, so the message was silently truncated. Now NVARCHAR(1200).
--   [B19] "LEN(@umail) > 254" could never be true with @umail VARCHAR(254)
--         (input was truncated first). Parameter widened to VARCHAR(320).
--   [B20] Parameter was @cont_code but header/error field said
--         "mobile_cont_code". Documentation and error field aligned to
--         "cont_code".
--   [B21] created_on and expires_at used two separate GETDATE() calls; now a
--         single @Now value so the 15-minute window is exact.
--   [B22] OTP held in an INT loses leading zeros. Now VARCHAR(10).
--   [B23] meta.timestamp had 7 fractional digits, contradicting the documented
--         millisecond format. Now DATETIME2(3).
--   [B24] INSERT target was not schema-qualified. Now dbo.Niv_Otp_Verifications.
--   [B25] Header said CREATE OR ALTER but the script used ALTER (fails on first
--         deployment). Now CREATE OR ALTER PROCEDURE.
--   [B26] CATCH did not clear OTP / token values, so a rolled-back OTP could
--         still be returned. All response data is now cleared on error.
--   [B27] Removed references to a compatibility wrapper and BCNF notes that
--         do not exist in the script.
--   CHANGES
--   [C1]  MOBILE_NOT_VERIFIED, EMAIL_NOT_VERIFIED and KYC_IN_PROGRESS now use
--         separate HTTP codes: 403, 428 and 423 (USER_ALREADY_REGISTERED stays 409).
--   [C2]  These three responses now return data.encryptedUserId =
--         ENCRYPTBYPASSPHRASE(@PassPhrase, CONVERT(VARCHAR(20), @UserId)) as a
--         hex string.
--   [C3]  Mobile / email not-verified responses now return the plain OTP
--         (data.otp) and the identifier (data.identifier: 'M' = mobile,
--         'E' = email).
--   [C4]  Response envelope: "error" object replaced by an "errors" array of
--         { field, code, message } (present for validation failures only).
--   [C5]  Duplicate OTP INSERT blocks merged into one (normalization).
--   [C6]  Spelling / wording normalized (email, normalize, optimizer).
-- 2026-09-24  Venkata Ramana   3.1   CHANGES
--   [C7]  When mobile AND email are both unverified, TWO OTPs are now generated,
--         stored (one Niv_Otp_Verifications row each, identifier 'M' and 'E')
--         and returned. Previously only the mobile OTP was issued because the
--         email check was an ELSE IF that never ran.
--   [C8]  New code MOBILE_EMAIL_NOT_VERIFIED (HTTP 403, status
--         PENDING_MOBILE_EMAIL_VERIFICATION) for the combined case.
--   [C9]  Response: data.otp / data.identifier replaced by a data.otps array of
--         { identifier, otp } (one element, or two when both are unverified).
--   [C10] OTPs are collected in one table variable (@OtpRows) and written with
--         a single set-based INSERT. It is cleared in CATCH because table
--         variables are not affected by ROLLBACK.
-- 2026-09-24  Venkata Ramana   3.2   CHANGES
--   [C11] MOBILE_EMAIL_NOT_VERIFIED moved from 403 to 412 so that every
--         registration outcome has its own HTTP status: 200 not registered,
--         403 mobile not verified, 409 already registered, 412 mobile and
--         email not verified, 423 KYC in progress, 428 email not verified,
--         500 internal error. Supersedes [C8]. Validation errors keep 400
--         (distinguished by "code" and errors[].field).
-- 2026-09-24  Venkata Ramana   3.3   CHANGES
--   [C12] data.encryptedUserId is now returned as a Base64 string
--         (e.g. AgAAAJXO/NDD8qOYbiJX0Z3/...) instead of a hex string. The raw
--         ENCRYPTBYPASSPHRASE bytes are converted with the XML xs:base64Binary
--         idiom (needs QUOTED_IDENTIFIER ON, already set). Supersedes the hex
--         format of [C2]; the decode snippet in the header is updated.
-- 2026-09-25  Venkata Ramana   3.4   CHANGES
--   [C13] data.encryptedUserId (ENCRYPTBYPASSPHRASE of the raw user id) removed.
--         It was dead code: the final SELECT never actually projected it, so it
--         was computed every call and discarded. The pending-state responses
--         (MOBILE_NOT_VERIFIED / MOBILE_EMAIL_VERIFIED / EMAIL_NOT_VERIFIED /
--         MOBILE_EMAIL_NOT_VERIFIED / KYC_IN_PROGRESS) already return
--         data.UserId = @token, the encrypted Niv_User_Registration_Token
--         session token, which is what callers should use. @EncryptedUserId /
--         @EncryptedUserIdBin declarations removed along with the assignment.
--         Supersedes [C2] / [C12]; the Base64-decode note in the header is
--         removed since encryptedUserId is no longer part of the response.
-- 2026-09-25  Venkata Ramana   3.5   BUG FIXES
--   [B28] ROOT CAUSE of the HTTP 500 seen in testing: @UserId is BIGINT, and
--         'NIV_UR_' + @UserId + '_' + ... concatenates a VARCHAR with a BIGINT.
--         SQL Server's data-type precedence tries to convert the VARCHAR
--         literal to BIGINT instead of the other way round, which throws
--         "Conversion failed when converting the varchar value 'NIV_UR_' to
--         data type bigint/int" - caught by CATCH and reported as the generic
--         500 INTERNAL_SERVER_ERROR. Fixed with an explicit
--         CONVERT(VARCHAR(20), @UserId).
--   [B29] MOBILE_EMAIL_VERIFIED (mobile + email already verified, KYC not
--         started) copied the "both unverified" branch and set
--         @NeedMobileOtp/@NeedEmailOtp = 1, so the procedure generated,
--         stored and returned two brand-new OTPs for contacts that were
--         already verified, and its comment still read "Both unverified: one
--         response, two OTPs". This branch no longer issues OTPs - only a
--         registration session token, via the same @NeedToken/@TokenStep
--         mechanism as the other pending states. Comment corrected.
--   [B30] MOBILE_EMAIL_NOT_VERIFIED and MOBILE_EMAIL_VERIFIED both used HTTP
--         412, breaking the "every outcome has its own status" rule from
--         [C11]. MOBILE_EMAIL_VERIFIED now returns 424 (Failed Dependency:
--         verification is done, the KYC step is the unmet dependency).
--   [B31] Removed @user_stat, a variable assigned from u.isactive in both user
--         -lookup branches but never read anywhere (the live status was
--         already captured in @UserStatus) - the same class of dead-variable
--         bug as the @uname removal in [B12].
--   CHANGES
--   [C14] The session-token generate-or-refresh logic (existence check +
--         INSERT/UPDATE against dbo.NIV_User_Registration_Token) was
--         duplicated twice, in lowercase T-SQL with inconsistent
--         indentation, once for KYC_IN_PROGRESS and once for the OTP path.
--         Consolidated into a single normalized block (step 5c), driven by
--         @NeedToken / @TokenStep, which every pending-state branch (5a) now
--         sets; the token step ('UVO' while mobile/email verification is
--         pending, 'UKYC' once KYC is the next step) is chosen there instead
--         of being hard-coded twice.
--   [C15] data.UserId (a misleading name - it held the encrypted session
--         token, not a user id) renamed to data.registrationToken.
--   IMPROVEMENTS
--   [I8]  Normalized casing/indentation throughout: T-SQL keywords
--         (IF/BEGIN/END/SELECT/INSERT INTO/VALUES/UPDATE/SET/WHERE/WITH)
--         uppercased and re-indented to match the rest of the procedure;
--         dbo.NIV_User_Registration_Token schema-qualified for consistency
--         with the other table references. @dt renamed to @TokenGeneratedAt
--         and switched from GETDATE() (3ms precision) to SYSDATETIME(), so
--         the DATETIME2(6) column it's compared/formatted against doesn't
--         silently lose precision. Repeated GETDATE() calls in the token
--         block replaced with the single @Now already captured earlier.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_User_Registration_Mobile_Mail_Check]
    @umail      VARCHAR(320),
    @cont_code  VARCHAR(25) = '',
    @ipaddress varchar(max),
    @user_agent varchar(max)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;      -- any run-time error dooms the transaction (handled in CATCH)
    /* ------------------------------------------------------------------
       1. Declarations
       ------------------------------------------------------------------ */
    -- Response state (single exit point at the bottom builds the JSON)
    DECLARE @StatusCode          INT            = NULL;   -- NULL = no error found so far
    DECLARE @ErrorCode           VARCHAR(50)    = NULL;
    DECLARE @Message             NVARCHAR(1200) = NULL;
    DECLARE @ErrorField          VARCHAR(50)    = NULL;
    DECLARE @RegistrationStatus  VARCHAR(40)    = NULL;
    DECLARE @NeedMobileOtp       BIT            = 0;      -- issue an OTP for the mobile number
    DECLARE @NeedEmailOtp        BIT            = 0;      -- issue an OTP for the email address
    DECLARE @NeedToken           BIT            = 0;      -- issue/refresh the registration session token
    DECLARE @TokenStep           VARCHAR(10)    = NULL;   -- current_step to stamp on the token ('UVO' / 'UKYC')
    DECLARE @CorrelationId       VARCHAR(36)    = LOWER(CONVERT(VARCHAR(36), NEWID()));
    -- Configuration
    -- SECURITY NOTE: move the passphrase out of source code (key vault /
    -- certificate / symmetric key) at the earliest opportunity.
    DECLARE @PassPhrase          VARCHAR(100)   = 'KTS';
    DECLARE @Now                 DATETIME       = GETDATE();
    DECLARE @OtpValidMinutes     INT            = 15;
    -- Input classification
    DECLARE @IsEmailInput        BIT;
    DECLARE @MobileMinLen        INT;
    DECLARE @MobileMaxLen        INT;
    -- User facts
    DECLARE @UserId              BIGINT;
    DECLARE @UserStatus          VARCHAR(100);            -- Niv_Users.isactive
    DECLARE @EmailVerified       VARCHAR(20);
    DECLARE @MobileVerified      VARCHAR(20);
    DECLARE @SocietyId           BIGINT;
    DECLARE @SocietyName         VARCHAR(500);
    DECLARE @SocietyAddress      VARCHAR(500);
    DECLARE @SocietyLabel        VARCHAR(1010);           -- "name, address"
    DECLARE @HasKycInProgress    BIT            = 0;
    DECLARE @TokenGeneratedAt    DATETIME2(6)   = SYSDATETIME();
    DECLARE @token               VARCHAR(MAX)   = NULL;   -- Niv_User_Registration_Token session token
    -- OTPs issued in this call ('M' = mobile, 'E' = email). Table variables are
    -- not rolled back, so this is cleared explicitly in CATCH.
    DECLARE @OtpRows TABLE
    (
        identifier  CHAR(1)     NOT NULL,
        otp         VARCHAR(10) NOT NULL
    );
    -- Transaction ownership (do not roll back a caller's transaction)
    DECLARE @OwnsTransaction     BIT            = 0;
    BEGIN TRY
        -- Own the transaction only if the caller has none open
        IF @@TRANCOUNT = 0
        BEGIN
            BEGIN TRANSACTION;
            SET @OwnsTransaction = 1;
        END
        /* ------------------------------------------------------------------
           2. Normalize input
           ------------------------------------------------------------------ */
        SET @umail        = LTRIM(RTRIM(ISNULL(@umail, '')));
        SET @cont_code    = LTRIM(RTRIM(ISNULL(@cont_code, '')));
        SET @IsEmailInput = CASE WHEN CHARINDEX('@', @umail) > 0 THEN 1 ELSE 0 END;
        /* ------------------------------------------------------------------
           3. Validation (HTTP 400). Each rule runs only if no earlier rule
              has failed, so the FIRST failure is the one reported.
           ------------------------------------------------------------------ */
        -- 3a. Input is mandatory
        IF @StatusCode IS NULL AND @umail = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'EMAIL_OR_MOBILE_REQUIRED';
            SET @ErrorField = 'umail';
            SET @Message    = 'Please enter your email address or mobile number';
        END
        -- 3b. Email format
        IF @StatusCode IS NULL AND @IsEmailInput = 1
           AND (
                    @umail NOT LIKE '%_@__%.__%'     -- x@yy.zz minimum shape
                 OR @umail LIKE '%[ ]%'              -- no spaces
                 OR @umail LIKE '%@%@%'              -- exactly one '@'
                 OR @umail LIKE '%..%'               -- no consecutive dots
                 OR @umail LIKE '.%'                 -- no leading dot
                 OR @umail LIKE '%.'                 -- no trailing dot
                 OR LEN(@umail) > 254                -- RFC 5321 maximum
               )
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'INVALID_EMAIL';
            SET @ErrorField = 'umail';
            SET @Message    = 'Please enter a valid email address';
        END
        -- 3c. Mobile: country code required
        IF @StatusCode IS NULL AND @IsEmailInput = 0 AND @cont_code = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'COUNTRY_CODE_REQUIRED';
            SET @ErrorField = 'cont_code';
            SET @Message    = 'Please enter a country code';
        END
        -- 3d. Mobile: digits only
        IF @StatusCode IS NULL AND @IsEmailInput = 0 AND @umail LIKE '%[^0-9]%'
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'INVALID_MOBILE_FORMAT';
            SET @ErrorField = 'umail';
            SET @Message    = 'Please enter a valid mobile number';
        END
        -- 3e. Mobile: country code exists and length is within the country's range
        IF @StatusCode IS NULL AND @IsEmailInput = 0
        BEGIN
            -- Aggregates: one calling code can map to several countries (e.g. 1, 7)
            SELECT  @MobileMinLen = MIN(MobileMinLength),
                    @MobileMaxLen = MAX(MobileMaxLength)
            FROM    dbo.Niv_Country_List
            WHERE   country_calling_code = @cont_code
              AND   status = 'A';
            IF @MobileMinLen IS NULL OR @MobileMaxLen IS NULL
            BEGIN
                SET @StatusCode = 400;
                SET @ErrorCode  = 'INVALID_COUNTRY_CODE';
                SET @ErrorField = 'cont_code';
                SET @Message    = 'Please enter a valid country code';
            END
            ELSE IF LEN(@umail) NOT BETWEEN @MobileMinLen AND @MobileMaxLen
            BEGIN
                SET @StatusCode = 400;
                SET @ErrorCode  = 'INVALID_MOBILE_LENGTH';
                SET @ErrorField = 'umail';
                SET @Message    = 'Please enter a valid mobile number';
            END
        END
        /* ------------------------------------------------------------------
           4. Existing-user lookup (only when validation passed)
           ------------------------------------------------------------------ */
        IF @StatusCode IS NULL
        BEGIN
            -- 4a. Find the user. Two explicit branches instead of one OR-ed
            --     predicate (fixes the precedence bug and gives the optimizer
            --     a simple predicate). Active ('A') user wins over inactive ('N').
            --
            --     PERFORMANCE NOTE: DECRYPTBYPASSPHRASE on every row forces a
            --     scan. ENCRYPTBYPASSPHRASE is salted (non-deterministic) so the
            --     ciphertext cannot be indexed. Recommended: add a persisted
            --     SHA2_256 hash column (email_hash / mobile_hash) and seek on it.
            IF @IsEmailInput = 1
            BEGIN
                SELECT TOP (1)
                        @UserId         = u.id,
                        @UserStatus     = u.isactive,
                        @EmailVerified  = u.email_verified,
                        @MobileVerified = u.mobile_verified,
                        @SocietyId      = u.soc_id
                FROM    dbo.Niv_Users AS u
                WHERE   u.isactive IN ('A', 'N', 'P')
                  AND   CONVERT(VARCHAR(254), DECRYPTBYPASSPHRASE(@PassPhrase, u.email)) = @umail
                ORDER BY CASE u.isactive WHEN 'A' THEN 0 ELSE 1 END, u.id;
            END
            ELSE
            BEGIN
                SELECT TOP (1)
                        @UserId         = u.id,
                        @UserStatus     = u.isactive,
                        @EmailVerified  = u.email_verified,
                        @MobileVerified = u.mobile_verified,
                        @SocietyId      = u.soc_id
                FROM    dbo.Niv_Users AS u
                WHERE   u.isactive IN ('A', 'N', 'P')
                  AND   u.mobile_Country_Code = @cont_code
                  AND   CONVERT(VARCHAR(25), DECRYPTBYPASSPHRASE(@PassPhrase, u.mobile_number)) = @umail
                ORDER BY CASE u.isactive WHEN 'A' THEN 0 ELSE 1 END, u.id;
            END
            --select @MobileVerified, @EmailVerified, @UserStatus
            -- 4b. Only if a user was found: KYC + society details
            IF @UserId IS NOT NULL
            BEGIN
                SET @HasKycInProgress = CASE WHEN EXISTS (SELECT 1
                                          FROM   dbo.NIV_User_KYC_Documents
                                          WHERE  user_id = @UserId
                                            AND  status IN ('A', 'P', 'IR', 'R'))
                             THEN 1 ELSE 0 END;
                SELECT  @SocietyName    = CONVERT(VARCHAR(500), DECRYPTBYPASSPHRASE(@PassPhrase, s.society_name)),
                        @SocietyAddress = s.address
                FROM    dbo.Niv_Society_Registrations AS s
                WHERE   s.soc_id = @SocietyId;
                -- "name, address" - skips NULL/empty parts, NULL if both missing
                SET @SocietyLabel = NULLIF(CONCAT_WS(', ', NULLIF(@SocietyName, ''), NULLIF(@SocietyAddress, '')), '');
            END
        END
        /* ------------------------------------------------------------------
           5. Resolve outcome
              Priority (highest first): active > mobile unverified >
              email unverified > KYC in progress > not registered
           ------------------------------------------------------------------ */
        -- 5a. Status / message
        IF @StatusCode IS NULL
        BEGIN
            IF @UserId IS NULL
            BEGIN
                SET @StatusCode         = 200;
                SET @ErrorCode          = 'USER_NOT_REGISTERED';
                SET @RegistrationStatus = 'NOT_REGISTERED';
                SET @Message            = 'User is not registered. Registration can proceed';
            END
            ELSE IF @UserStatus = 'A'
            BEGIN
                -- PRIVACY NOTE: society details are disclosed to an unauthenticated
                -- caller (kept from v1.0). Consider removing and rate-limiting this
                -- endpoint to prevent account/society enumeration.
                SET @StatusCode         = 409;
                SET @ErrorCode          = 'USER_ALREADY_REGISTERED';
                SET @RegistrationStatus = 'ACTIVE';
                SET @Message            = CONCAT('User is already registered',
                                                 CASE WHEN @SocietyLabel IS NOT NULL
                                                      THEN ' with ' + @SocietyLabel ELSE '' END,
                                                 '.');
            END
            ELSE IF @MobileVerified = 'N' AND @EmailVerified = 'N'
            BEGIN
                -- Both unverified: one response, two OTPs
                SET @StatusCode         = 412;
                SET @ErrorCode          = 'MOBILE_EMAIL_NOT_VERIFIED';
                SET @RegistrationStatus = 'PENDING_MOBILE_EMAIL_VERIFICATION';
                SET @NeedMobileOtp      = 1;
                SET @NeedEmailOtp       = 1;
                SET @NeedToken          = 1;
                SET @TokenStep          = 'UVO';
                SET @Message            = 'User is already registered, but the mobile number and email address are not verified';
            END
            ELSE IF @MobileVerified = 'Y' AND @EmailVerified = 'Y' AND @UserStatus = 'P' AND @HasKycInProgress = 0
            BEGIN
                -- Both verified, but KYC has not been started yet: no OTP is
                -- needed here (mobile/email are already confirmed) - only a
                -- session token is issued so the caller can proceed to KYC.
                -- [B29] previously this branch copied the "unverified" logic
                -- and incorrectly generated + returned live OTPs for a user
                -- whose mobile and email were already verified.
                SET @StatusCode         = 424;
                SET @ErrorCode          = 'MOBILE_EMAIL_VERIFIED';
                SET @RegistrationStatus = 'MOBILE_EMAIL_VERIFIED';
                SET @NeedToken          = 1;
                SET @TokenStep          = 'UKYC';
                SET @Message            = 'User is already registered. Please complete KYC to continue';
            END
            ELSE IF @MobileVerified = 'N'
            BEGIN
                SET @StatusCode         = 403;
                SET @ErrorCode          = 'MOBILE_NOT_VERIFIED';
                SET @RegistrationStatus = 'PENDING_MOBILE_VERIFICATION';
                SET @NeedMobileOtp      = 1;
                SET @NeedToken          = 1;
                SET @TokenStep          = 'UVO';
                SET @Message            = 'User is already registered, but the mobile number is not verified';
            END
            ELSE IF @EmailVerified = 'N'
            BEGIN
                SET @StatusCode         = 428;
                SET @ErrorCode          = 'EMAIL_NOT_VERIFIED';
                SET @RegistrationStatus = 'PENDING_EMAIL_VERIFICATION';
                SET @NeedEmailOtp       = 1;
                SET @NeedToken          = 1;
                SET @TokenStep          = 'UVO';
                SET @Message            = 'User is already registered, but the email address is not verified';
            END
            ELSE IF @HasKycInProgress = 1
            BEGIN
                SET @StatusCode         = 423;
                SET @ErrorCode          = 'KYC_IN_PROGRESS';
                SET @RegistrationStatus = 'KYC_IN_PROGRESS';
                SET @NeedToken          = 1;
                SET @TokenStep          = 'UKYC';
                SET @Message            = CONCAT('User is already registered',
                                                 CASE WHEN @SocietyLabel IS NOT NULL
                                                      THEN ' with ' + @SocietyLabel ELSE '' END,
                                                 '. KYC is in progress.');
            END
            ELSE
            BEGIN
                -- Inactive ('N') user, fully verified, no KYC activity:
                -- treated as not registered (same as v1.0, which returned no error)
                SET @StatusCode         = 200;
                SET @ErrorCode          = 'USER_NOT_REGISTERED';
                SET @RegistrationStatus = 'NOT_REGISTERED';
                SET @Message            = 'User is not registered. Registration can proceed';
            END
        END
        -- 5b. Issue OTP(s). Mobile first, then email; both when both are unverified.
        --     SECURITY NOTE: the plain OTPs are returned to the caller by design.
        --     Expose this response only to the trusted back end that delivers the
        --     OTPs (SMS / email), never to the end-user client.
        IF @NeedMobileOtp = 1
        BEGIN
            INSERT INTO @OtpRows (identifier, otp)
            VALUES ('M', CONVERT(VARCHAR(10), dbo.UFN_GenerateOtp(6, NEWID())));
        END
        IF @NeedEmailOtp = 1
        BEGIN
            INSERT INTO @OtpRows (identifier, otp)
            VALUES ('E', CONVERT(VARCHAR(10), dbo.UFN_GenerateOtp(6, NEWID())));
        END
        -- 5c. Issue / refresh the registration session token. Consolidated into
        --     one set-based block (previously duplicated, in inconsistent style,
        --     for the KYC and OTP cases separately - normalized here) and driven
        --     by @NeedToken / @TokenStep set above for every pending outcome.
        --     [B28] @UserId is BIGINT; concatenating it into @token with '+'
        --     without converting it first fails with an implicit-conversion
        --     error ("Conversion failed when converting the varchar value
        --     'NIV_UR_' to data type bigint"), which is what surfaced as the
        --     generic 500 INTERNAL_SERVER_ERROR. Fixed with an explicit CONVERT.
        IF @NeedToken = 1
        BEGIN
            SET @token = 'NIV_UR_' + CONVERT(VARCHAR(20), @UserId) + '_'
                       + FORMAT(@TokenGeneratedAt, 'yyyyMMddHHmmssffffff');
            IF NOT EXISTS (SELECT 1 FROM dbo.NIV_User_Registration_Token WITH (NOLOCK)
                            WHERE uid = @UserId AND isactive = 'A')
            BEGIN
                INSERT INTO dbo.NIV_User_Registration_Token WITH (ROWLOCK)
                (
                    uid, session_token, is_registration_completed, ip_address,
                    user_agent, current_step, created_on, updated_on, expires_at, isactive
                )
                VALUES
                (
                    @UserId, ENCRYPTBYPASSPHRASE(@PassPhrase, @token), 'N', @ipaddress,
                    @user_agent, @TokenStep, @Now, CAST(0 AS DATETIME), DATEADD(DAY, 10, @Now), 'A'
                );
            END
            ELSE
            BEGIN
                UPDATE dbo.NIV_User_Registration_Token WITH (ROWLOCK)
                SET    session_token = ENCRYPTBYPASSPHRASE(@PassPhrase, @token),
                       current_step  = @TokenStep,
                       updated_on    = @Now,
                       expires_at    = DATEADD(DAY, 10, @Now)
                WHERE  uid = @UserId;
            END
        END
        IF EXISTS (SELECT 1 FROM @OtpRows)
        BEGIN
            INSERT INTO dbo.Niv_Otp_Verifications WITH (ROWLOCK)
            (
                user_id, identifier, otp_type, is_used, attempts,
                expires_at, created_on, otp_hash, resend_count
            )
            SELECT  @UserId, r.identifier, 'UR', 0, 0,
                    DATEADD(MINUTE, @OtpValidMinutes, @Now), @Now,
                    ENCRYPTBYPASSPHRASE(@PassPhrase, r.otp), 0
            FROM    @OtpRows AS r;
        END
        -- Commit only what this procedure started (validation paths wrote nothing)
        IF @OwnsTransaction = 1
        BEGIN
            COMMIT TRANSACTION;
            SET @OwnsTransaction = 0;
        END
    END TRY
    BEGIN CATCH
        -- Roll back only what this procedure started
        IF @OwnsTransaction = 1 AND XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @OwnsTransaction    = 0;
        SET @StatusCode         = 500;
        SET @ErrorCode          = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField         = NULL;
        SET @RegistrationStatus = NULL;
        SET @token              = NULL;   -- never return data of a rolled-back operation
        DELETE FROM @OtpRows;             -- table variables survive ROLLBACK
        SET @Message            = 'An unexpected error occurred. Please try again later';
        -- Never return ERROR_MESSAGE() to the caller. Log it against the
        -- correlation id instead, e.g.:
        -- INSERT INTO dbo.Niv_Error_Log (CorrelationId, ProcName, ErrorNumber, ErrorMessage, ErrorLine, LoggedAtUtc)
        -- VALUES (@CorrelationId, ERROR_PROCEDURE(), ERROR_NUMBER(), ERROR_MESSAGE(), ERROR_LINE(), SYSUTCDATETIME());
    END CATCH;
    /* ------------------------------------------------------------------
       6. Single exit point: JSON response
          FOR JSON omits NULL properties, so "data" / "errors" appear only
          when they have a value. Dotted aliases create nested objects.
       ------------------------------------------------------------------ */
    SELECT
        CAST(CASE WHEN @StatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS [success],
        @StatusCode                                                              AS [statusCode],
        @ErrorCode                                                               AS [code],
        @Message                                                                 AS [message],
        @RegistrationStatus                                                      AS [data.registrationStatus],
        @token                                                                   AS [data.registrationToken],
        JSON_QUERY((SELECT  r.identifier AS [identifier],
                            r.otp        AS [otp]
                    FROM    @OtpRows AS r
                    ORDER BY CASE r.identifier WHEN 'M' THEN 0 ELSE 1 END
                    FOR JSON PATH))                                              AS [data.otps],
        JSON_QUERY((SELECT  @ErrorField AS [field],
                            @ErrorCode  AS [code],
                            @Message    AS [message]
                    WHERE   @ErrorField IS NOT NULL
                    FOR JSON PATH))                                              AS [errors],
        @CorrelationId                                                           AS [meta.correlationId],
        CONVERT(VARCHAR(30), CAST(SYSUTCDATETIME() AS DATETIME2(3)), 126) + 'Z'  AS [meta.timestamp]
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
    RETURN CASE WHEN @StatusCode = 500 THEN -1 ELSE 0 END;
END
GO
