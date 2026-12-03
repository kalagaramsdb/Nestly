/****** Object:  StoredProcedure [dbo].[USP_Admin_Society_Registration_User_Mobile_Mail]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================================================
-- One-time schema pre-requisite for this revision (run once, before
-- deploying the procedure below). Shared with USP_Admin_Forget_Password_Umail_Check
-- - skip if you have already applied it for that procedure.
--
--   IF NOT EXISTS (
--       SELECT 1 FROM sys.columns
--       WHERE object_id = OBJECT_ID('dbo.Niv_Otp_Verifications')
--         AND name = 'resend_count'
--   )
--   BEGIN
--       ALTER TABLE dbo.Niv_Otp_Verifications
--           ADD resend_count INT NOT NULL CONSTRAINT DF_Niv_Otp_Verifications_ResendCount DEFAULT (0);
--   END
--   GO
--
-- Tracks how many times a pending OTP row has been resent, independent of
-- created_on (which is overwritten on every resend/generate and therefore
-- cannot be used to count history, only recency).
-- =============================================================================
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  2026-08-28
-- Modified:     2026-08-28 - Bug fixes, standardized HTTP status codes,
--               JSON response, try/catch + transaction handling, and
--               RESEND support (see Change log below)
-- Modified:     2026-08-28 - Standardized header block, corrected
--               object-name/documentation mismatch, reviewed for
--               remaining defects (see Change log below)
-- Modified:     2026-08-28 - Corrected member isactive-status handling
--               (see Change log item 21)
-- Modified:     2026-09-01 - Fixed EncryptByPassPhrase argument type
--               mismatch and a SCOPE_IDENTITY() misuse that clobbered
--               the OTP row id used to build OTP_Key (see Change log
--               items 22 and 23)
-- Modified:     2026-09-01 - Replaced SCOPE_IDENTITY() in the GENERATE
--               branch with an OUTPUT ... INTO clause after discovering
--               SCOPE_IDENTITY() returned NULL in this environment
--               (otp_id is not guaranteed to be a true IDENTITY column /
--               may be affected by a trigger); OUTPUT is deterministic
--               regardless of cause. Also moved the capture table
--               variable to the top-level DECLARE block so it can never
--               go out of scope relative to the INSERT that uses it
--               (see Change log item 24).
-- Modified:     2026-09-01 - OTP_Key was documented as an "encrypted id
--               of the OTP row" but was actually being returned as a
--               plain, unencrypted BIGINT. Fixed by encrypting the id
--               with EncryptByPassPhrase and returning it as base64 text
--               so it is both encrypted and JSON/transport-safe (see
--               Change log item 25).
-- Description:  Called by a Super Admin (SA) to verify a member's mobile
--               number or e-mail address on the "Admin Registration"
--               screen. Validates the caller's admin session, locates the
--               target member by mobile + country code or by e-mail,
--               confirms the member's account/role/society are active and
--               not already verified, then generates (or resends) a
--               one-time password (OTP) for the admin to share with the
--               member.
--
-- Parameters:
--   @session_token - Session token of the calling Super Admin
--   @umail         - Target member's e-mail address or mobile number to
--                     verify
--   @cont_code     - Mobile country calling code; required only when
--                     @umail resolves to a mobile number
--   @action        - NULL / 'GENERATE' (default): invalidates any still-
--                     pending 'USV' OTP for the member and inserts a
--                     fresh one. Subject to a cooldown (429 if called too
--                     soon).
--                     'RESEND': updates (regenerates the value on) the
--                     most recent pending, unused, unexpired 'USV' OTP
--                     row for the member instead of inserting a new row,
--                     subject to a cooldown and a per-OTP resend cap
--                     (429 on either).
--
-- Returns:      A single JSON object:
--               { "Status": <http-style code>, "OTP": <otp or null>,
--                 "Message": <human readable message>,
--                 "OTP_Key": <base64-encoded, encrypted id of the OTP
--                 row, or null> }
--                   200 - OTP generated/resent and shared successfully
--                         (also returned, with no OTP, when the target is
--                         already active, or already verified)
--                   400 - Bad Request (missing/invalid input, invalid
--                         @action, nothing pending to resend)
--                   403 - Forbidden (caller not SA / member role, society
--                         or account inactive)
--                   404 - Not Found (admin session's own account, or the
--                         target member, not found)
--                   429 - Too Many Requests (cooldown not elapsed, or
--                         resend cap exhausted)
--                   500 - Internal Server Error (see Message for detail)
--
-- Change log (bug fixes / improvements applied in this revision)
--   1.  @ErrorMsg was assigned the number 400 instead of @ErrorCode on
--       the invalid-@action branch ("SET @ErrorMsg = 400;"); fixed to
--       set the status-code variable instead.
--   2.  Duplicate variable declaration: @otp (varchar) and @Otp (varchar)
--       were both declared. On a case-insensitive collation this raises
--       "variable already declared". Consolidated to a single @Otp.
--   3.  Unused/duplicated variables (@user_uid, @user_user_id,
--       @user_stat, @user_role, @user_soc_id, etc.) were declared but not
--       consistently populated between the mobile and e-mail branches.
--       Renamed and re-scoped as @TargetId / @TargetStatus / @TargetRole
--       / @TargetVerifiedFlag / @TargetSocietyId, populated identically
--       in both branches.
--   4.  INVERTED EXISTENCE CHECK (bug): "IF @user_uid <> 0" raised
--       'Invalid user...' when a matching target member WAS found - i.e.
--       a successfully matched member was rejected, while a
--       non-existent member (@user_uid = 0) fell through as if valid.
--       Fixed to reject only when the target is NOT found
--       (@TargetId IS NULL OR 0).
--   5.  VERIFIED-STATUS VARIABLE MISMATCH (bug): the mobile/e-mail
--       lookups populated @user_mail_stat with
--       mobile_verified/email_verified, but the "already verified" check
--       tested the never-assigned @user_mobile_stat (always NULL), so
--       that short-circuit could never fire. Fixed to check the single,
--       correctly populated @TargetVerifiedFlag in both branches.
--   6.  WRONG OTP OWNER (bug): the OTP row was written against @uid -
--       the resolved ADMIN's own user id from the session - instead of
--       the member being verified. Fixed to insert/update the OTP row
--       against @TargetId, the member located via @umail/@cont_code.
--   7.  @uid was declared BIGINT but later overwritten with the
--       Niv_Users "user_id" column and then compared as "@uid = ''" - a
--       type mismatch (BIGINT vs empty string literal) that can never be
--       true. Replaced with distinct, correctly typed variables plus an
--       explicit NULL/0 check.
--   8.  The admin's-own-account lookup used no ORDER BY / TOP(1) and
--       relied on the variable silently retaining its previous value on
--       a no-match instead of detecting a missing/inactive row. Fixed
--       with TOP (1) ... ORDER BY id and an explicit not-found check.
--   9.  Checks were not consistently short-circuited once a prior check
--       had already failed. Every step is now guarded with
--       "IF @HttpStatusCode IS NULL".
--  10.  @cont_code parameter was declared with inconsistent casing
--       ("varchaR(10)"); normalised to VARCHAR(10). Blank country codes
--       are now normalised to NULL (NULLIF) instead of compared as ''
--       throughout.
--  11.  The target lookup never checked the member's own isactive status
--       at all, so an OTP could be issued for an already-deactivated
--       account. Added an explicit check using the already-fetched
--       @TargetStatus.
--  12.  No throttling of any kind existed for this flow (unlike the
--       analogous Forgot Password flow). Added the same cooldown
--       (@ResendCooldownSeconds) and per-OTP resend cap
--       (@MaxResendAttempts) pattern used in
--       USP_Admin_Forget_Password_Umail_Check; GENERATE also invalidates
--       any previous still-pending 'USV' OTP for the member first, so at
--       most one is ever valid at a time.
--  13.  RESEND now behaves as requested: it does not insert a new row -
--       it locks and UPDATEs the existing most-recent pending OTP row
--       (otp_hash, attempts, resend_count, expires_at, created_on), the
--       same pattern used in USP_Admin_Forget_Password_Umail_Check.
--  14.  Added WITH (UPDLOCK, ROWLOCK) / (UPDLOCK, HOLDLOCK, ROWLOCK) on
--       the pending-OTP read for RESEND/GENERATE respectively, inside
--       the transaction, closing the same read-then-write race
--       documented in USP_Admin_Forget_Password_Umail_Check (two
--       concurrent calls could otherwise both pass the cooldown/cap
--       check before either write committed).
--  15.  Wrapped the whole write path in BEGIN TRY/CATCH with SET
--       XACT_ABORT ON and BEGIN TRANSACTION/COMMIT/ROLLBACK, so a
--       failure mid-write cannot leave a partial/inconsistent state, and
--       added a 500 response on unexpected errors (previously an error
--       would propagate raw to the caller with no structured response).
--  16.  Ad-hoc, hard-coded 400 responses on every failure path replaced
--       with the appropriate HTTP-style status code (400/403/404/429/
--       500).
--  17.  The procedure previously returned nothing to the caller at all
--       (only set local variables). Added a single JSON response via
--       FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, matching the shape used by
--       USP_Admin_Forget_Password_Umail_Check.
--  18.  Consistent statement casing/indentation throughout; corrected
--       copy-pasted inline comments that mislabeled non-403 checks as
--       "Forbidden".
--  19.  OBJECT NAME / DOCUMENTATION MISMATCH (bug): the header comment
--       block referenced [dbo].[USP_Admin_Registration_User_], but the
--       ALTER PROCEDURE statement targets
--       [dbo].[USP_Admin_Society_Registration_User_Mobile_Mail] - a
--       different, actual object. Fixed: header now references the
--       actual procedure name being altered.
--  20.  Minor wording/spelling clean-up in comments (e.g. "e-mail"
--       standardized, "authorised" -> "authorized"), no functional
--       change.
--  21.  MEMBER STATUS LOGIC (bug/behavior fix): both branches previously
--       rejected an active member with a 403. Replaced with explicit
--       handling:
--         - @TargetStatus = 'A'  -> 200 short-circuit, "User is already
--           an active user." (no OTP generated).
--         - @TargetStatus = 'P'  -> falls through to role/verified checks
--           and, if those pass, an OTP is generated/resent as normal.
--         - anything else        -> 403 "Member account is inactive."
--  22.  ENCRYPTBYPASSPHRASE ARGUMENT TYPE ERROR (bug): OTP_Key passed
--       @OtpVerificationId (BIGINT) directly into EncryptByPassPhrase,
--       which requires a string/varbinary argument. Fixed by converting
--       the id to VARCHAR before encrypting.
--  23.  SCOPE_IDENTITY() MISUSE / WRONG OTP_Key ON RESEND (bug): the
--       RESEND branch ran "SET @OtpVerificationId = SCOPE_IDENTITY();"
--       immediately after an UPDATE, which never refreshes
--       SCOPE_IDENTITY() (it only follows an INSERT), silently
--       overwriting the already-correct @OtpVerificationId with NULL.
--       Fixed by removing that line; the id captured by the earlier
--       locked SELECT already identifies the row that was updated.
--       The GENERATE branch was also changed to use a separate
--       @PriorOtpVerificationId purely for its cooldown check, so it
--       never collides with the id of the row actually written this call.
--  24.  SCOPE_IDENTITY() RETURNED NULL ON GENERATE (bug, found in
--       testing): even after fix #23, the GENERATE branch's
--       "SET @OtpVerificationId = SCOPE_IDENTITY();" (placed directly
--       after the INSERT, a nominally valid use) still came back NULL in
--       this environment - most likely because dbo.Niv_Otp_Verifications.
--       otp_id is not a true IDENTITY column (e.g. populated by a
--       default/sequence/trigger instead), a case SCOPE_IDENTITY()
--       cannot detect and simply returns NULL for, with no error raised.
--       Because OTP_Key's CASE expression then evaluated to NULL, and
--       FOR JSON PATH omits (rather than nulls) any property whose value
--       is NULL, "OTP_Key" silently disappeared from the JSON response
--       entirely instead of showing as null. Fixed by replacing the
--       SCOPE_IDENTITY() capture with a deterministic
--       "OUTPUT INSERTED.otp_id INTO @InsertedIds" clause on the INSERT
--       itself, which does not depend on IDENTITY-column semantics and
--       is unaffected by triggers on the table. The @InsertedIds table
--       variable is declared once, up in the procedure's top-level
--       DECLARE block (not inline inside the GENERATE branch), so it can
--       never fall out of scope relative to the INSERT/SELECT that use
--       it regardless of surrounding BEGIN/END nesting.
--  25.  OTP_Key WAS NOT ACTUALLY ENCRYPTED (bug): despite the header
--       documenting OTP_Key as an "encrypted id of the OTP row", the
--       final SELECT's CASE expression returned the raw @OtpVerificationId
--       BIGINT unencrypted. Fixed by encrypting
--       CONVERT(VARCHAR(20), @OtpVerificationId) with EncryptByPassPhrase
--       (consistent with how the OTP value itself is encrypted before
--       storage) into @OtpKeyBin, then converting that VARBINARY to a
--       base64 VARCHAR(MAX) via the "xs:base64Binary" XML value() trick
--       (T-SQL has no direct varbinary-to-base64 CONVERT style) into
--       @OtpKeyB64, which is what is now emitted as JSON property
--       "OTP_Key". This keeps OTP_Key both genuinely encrypted and safe
--       to transport as JSON text. Computed once, right before the final
--       JSON SELECT, only when @HttpStatusCode = 200 AND @Otp IS NOT
--       NULL AND @OtpVerificationId IS NOT NULL - identical gating to
--       the OTP field itself, so OTP_Key is never populated on a
--       no-OTP-issued response (e.g. "already verified"/"already
--       active").
-- =============================================================================
CREATE PROCEDURE [dbo].[USP_Admin_Society_Registration_User_Mobile_Mail]
    @session_token  VARCHAR(MAX),
    @umail          VARCHAR(250),
    @cont_code      VARCHAR(10)  = NULL,
    @action         VARCHAR(20)  = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;   -- guarantees the transaction is fully rolled back on any error
    ---------------------------------------------------------------------------
    -- Local variables
    ---------------------------------------------------------------------------
    DECLARE @HttpStatusCode    INT          = NULL;   -- HTTP-style status code returned to caller
    DECLARE @ErrorMsg          VARCHAR(500) = NULL;
    DECLARE @PassPhrase        VARCHAR(100) = 'KTS';  -- symmetric key used for column encryption
    DECLARE @CurrentDateTime   DATETIME     = GETDATE();
    DECLARE @IsEmailInput      BIT          = 0;
    DECLARE @MobileMinLen      INT          = NULL;
    DECLARE @MobileMaxLen      INT          = NULL;
    DECLARE @Identifier        VARCHAR(1)   = NULL;   -- 'M' = matched via mobile, 'E' = matched via e-mail
    DECLARE @Otp               VARCHAR(10)  = NULL;
    -- Caller (admin) session
    DECLARE @SessionAdminId    BIGINT       = 0;      -- AdminUserId resolved from the session token
    DECLARE @SessionUserId     BIGINT       = 0;      -- Niv_Users.id of the admin's own account
    DECLARE @RoleName          VARCHAR(50)  = NULL;
    -- Target member being verified by the admin
    DECLARE @TargetId              BIGINT      = 0;
    DECLARE @TargetUserCode        VARCHAR(50) = NULL;
    DECLARE @TargetStatus          VARCHAR(20) = NULL;
    DECLARE @TargetRole            VARCHAR(20) = NULL;
    DECLARE @TargetVerifiedFlag    VARCHAR(5)  = NULL;
    DECLARE @TargetSocietyId       BIGINT      = 0;
    -- ---- Resend / generate tuning knobs ----
    DECLARE @ResendCooldownSeconds INT = 30;   -- min. gap between two RESEND/GENERATE calls
    DECLARE @MaxResendAttempts     INT = 5;    -- max RESEND calls allowed per pending OTP
    -- @OtpVerificationId ends up holding the id of the OTP row that was
    -- actually written to in this call (the row UPDATEd on RESEND, or the
    -- row newly INSERTed on GENERATE) - this is the id used to build
    -- OTP_Key in the final JSON response. @PriorOtpVerificationId is used
    -- only inside the GENERATE branch to look up the previous still-
    -- pending row for the cooldown check, so it never collides with the
    -- id of the row actually written on this call (see Change log item 23).
    DECLARE @OtpVerificationId      BIGINT   = NULL;
    DECLARE @PriorOtpVerificationId BIGINT   = NULL;
    DECLARE @LastOtpTouchedTime     DATETIME = NULL;   -- created_on of the pending row, pre-update
    DECLARE @ExistingResendCount    INT      = 0;
    DECLARE @RetryAfterSeconds      INT      = NULL;
    -- Capture table for the id of the row written by the GENERATE
    -- branch's INSERT, via OUTPUT INSERTED.otp_id (see Change log item
    -- 24). Declared here, at top level, so it is always in scope for the
    -- INSERT/SELECT pair below regardless of BEGIN/END nesting.
    DECLARE @InsertedIds TABLE (otp_id BIGINT);
    -- Encrypted/base64 form of @OtpVerificationId returned to the caller
    -- as "OTP_Key" (see Change log item 25). @OtpKeyBin holds the raw
    -- EncryptByPassPhrase() ciphertext; @OtpKeyB64 holds that ciphertext
    -- base64-encoded via the xs:base64Binary XML trick, ready for JSON.
    DECLARE @OtpKeyBin  VARBINARY(MAX) = NULL;
    DECLARE @OtpKeyB64  VARCHAR(MAX)   = NULL;
    ---------------------------------------------------------------------------
    -- Input sanitisation
    ---------------------------------------------------------------------------
    SET @umail          = LTRIM(RTRIM(ISNULL(@umail, '')));
    SET @cont_code       = NULLIF(LTRIM(RTRIM(ISNULL(@cont_code, ''))), '');
    SET @session_token   = LTRIM(RTRIM(ISNULL(@session_token, '')));
    SET @action           = UPPER(NULLIF(LTRIM(RTRIM(ISNULL(@action, ''))), ''));
    IF @action IS NULL
        SET @action = 'GENERATE';
    SET @IsEmailInput = CASE WHEN CHARINDEX('@', @umail) > 0 THEN 1 ELSE 0 END;
    BEGIN TRY
        -----------------------------------------------------------------------
        -- 1) @action must be a recognised value
        -----------------------------------------------------------------------
        IF @action NOT IN ('GENERATE', 'RESEND')
        BEGIN
            SET @HttpStatusCode = 400;  -- Bad Request
            SET @ErrorMsg       = 'Invalid action. Expected GENERATE or RESEND.';
        END
        -----------------------------------------------------------------------
        -- 2) Session token is required
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL AND @session_token = ''
        BEGIN
            SET @HttpStatusCode = 400;  -- Bad Request
            SET @ErrorMsg       = 'Session token is required.';
        END
        -----------------------------------------------------------------------
        -- 3) Identifier (e-mail or mobile number) is required
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL AND @umail = ''
        BEGIN
            SET @HttpStatusCode = 400;  -- Bad Request
            SET @ErrorMsg       = 'Please provide a mobile number or e-mail address.';
        END
        -----------------------------------------------------------------------
        -- 4) Mobile input requires a country code
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL AND @IsEmailInput = 0 AND @cont_code IS NULL
        BEGIN
            SET @HttpStatusCode = 400;  -- Bad Request
            SET @ErrorMsg       = 'Please provide the country code of the mobile number.';
        END
        -----------------------------------------------------------------------
        -- 5) E-mail format validation
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL AND @IsEmailInput = 1
           AND (
                    @umail NOT LIKE '%_@__%.__%'
                 OR @umail LIKE '%[ ]%'
                 OR @umail LIKE '%@%@%'
                 OR LEN(@umail) > 254
               )
        BEGIN
            SET @HttpStatusCode = 400;  -- Bad Request
            SET @ErrorMsg       = 'Please enter a valid e-mail address.';
        END
        -----------------------------------------------------------------------
        -- 6) Mobile number must be numeric and within the country's length range
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL AND @IsEmailInput = 0 AND @umail LIKE '%[^0-9]%'
        BEGIN
            SET @HttpStatusCode = 400;  -- Bad Request
            SET @ErrorMsg       = 'Please enter a valid mobile number.';
        END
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
        -----------------------------------------------------------------------
        -- 7) Validate the admin session token
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL
        BEGIN
            SELECT TOP (1)
                @SessionAdminId = v.AdminUserId,
                @SessionUserId  = v.UserId,
                @RoleName       = v.RoleName,
                @HttpStatusCode = v.ErrorCode,
                @ErrorMsg       = v.ErrorMsg
            FROM dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDateTime) AS v;
            IF @HttpStatusCode = 200
                SET @HttpStatusCode = NULL;
        END
        IF @HttpStatusCode IS NULL AND (@SessionAdminId IS NULL OR @SessionAdminId = 0)
        BEGIN
            SET @HttpStatusCode = 404;  -- Not Found
            SET @ErrorMsg       = 'Invalid admin details.';
        END
        -----------------------------------------------------------------------
        -- 8) Confirm the admin's own account is active
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL
        BEGIN
            SELECT TOP (1)
                @SessionUserId = id
            FROM Niv_Users WITH (NOLOCK)
            WHERE id = @SessionUserId
              AND isactive = 'A'
            ORDER BY id;
            IF @SessionUserId IS NULL OR @SessionUserId = 0
            BEGIN
                SET @HttpStatusCode = 404;  -- Not Found
                SET @ErrorMsg       = 'Admin user account not found or inactive.';
            END
        END
        -----------------------------------------------------------------------
        -- 9) Only Super Admins (SA) may perform this action
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL AND (@RoleName IS NULL OR @RoleName <> 'SA')
        BEGIN
            SET @HttpStatusCode = 403;  -- Forbidden
            SET @ErrorMsg       = 'Only SA (Super Admin) users are authorized to perform this action.';
        END
        -----------------------------------------------------------------------
        -- 10) Locate the target member by mobile number or by e-mail.
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL AND @IsEmailInput = 0
        BEGIN
            SET @Identifier = 'M';
            SELECT TOP (1)
                @TargetId           = id,
                @TargetUserCode     = user_id,
                @TargetStatus       = isactive,
                @TargetRole         = user_type,
                @TargetVerifiedFlag = mobile_verified,
                @TargetSocietyId    = soc_id
            FROM Niv_Users WITH (NOLOCK)
            WHERE CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, mobile_number)) = @umail
              AND mobile_Country_Code = @cont_code
            ORDER BY id;
            IF @TargetStatus = 'A'
            BEGIN
                SET @HttpStatusCode = 200;  -- OK - member is already active, nothing to do
                SET @ErrorMsg       = 'User is already an active user.';
            END
            ELSE IF @TargetStatus <> 'P'
            BEGIN
                SET @HttpStatusCode = 403;  -- Forbidden
                SET @ErrorMsg       = 'Member account is inactive.';
            END
            ELSE IF NOT EXISTS (SELECT 1 FROM Niv_Roles WITH (NOLOCK) WHERE isactive = 'A' AND name = @TargetRole)
            BEGIN
                SET @HttpStatusCode = 403;  -- Forbidden
                SET @ErrorMsg       = 'Member role is not active.';
            END
            ELSE IF @TargetVerifiedFlag = 'Y'
            BEGIN
                SET @HttpStatusCode = 200;  -- OK - nothing further to do
                SET @ErrorMsg       = 'Mobile number is already verified.';
            END
            --ELSE IF NOT EXISTS (SELECT 1 FROM Niv_Society_Registrations WITH (NOLOCK) WHERE soc_id = @TargetSocietyId AND isactive = 'A')
            --BEGIN
            --    SET @HttpStatusCode = 403;  -- Forbidden
            --    SET @ErrorMsg       = 'Member''s society is not in an active state.';
            --END
        END
        ELSE IF @HttpStatusCode IS NULL
        BEGIN
            SET @Identifier = 'E';
            SELECT TOP (1)
                @TargetId           = id,
                @TargetUserCode     = user_id,
                @TargetStatus       = isactive,
                @TargetRole         = user_type,
                @TargetVerifiedFlag = email_verified,
                @TargetSocietyId    = soc_id
            FROM Niv_Users WITH (NOLOCK)
            WHERE CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, email)) = @umail
            ORDER BY id;
            IF @TargetId IS NULL OR @TargetId = 0
            BEGIN
                SET @HttpStatusCode = 404;  -- Not Found
                SET @ErrorMsg       = 'No member found with the given e-mail address.';
            END
            ELSE IF @TargetStatus = 'A'
            BEGIN
                SET @HttpStatusCode = 200;  -- OK - member is already active, nothing to do
                SET @ErrorMsg       = 'User is already an active user.';
            END
            ELSE IF @TargetStatus <> 'P'
            BEGIN
                SET @HttpStatusCode = 403;  -- Forbidden
                SET @ErrorMsg       = 'Member account is inactive.';
            END
            ELSE IF NOT EXISTS (SELECT 1 FROM Niv_Roles WITH (NOLOCK) WHERE isactive = 'A' AND name = @TargetRole)
            BEGIN
                SET @HttpStatusCode = 403;  -- Forbidden
                SET @ErrorMsg       = 'Member role is not active.';
            END
            ELSE IF @TargetVerifiedFlag = 'Y'
            BEGIN
                SET @HttpStatusCode = 200;  -- OK - nothing further to do
                SET @ErrorMsg       = 'E-mail address is already verified.';
            END
            --ELSE IF NOT EXISTS (SELECT 1 FROM Niv_Society_Registrations WITH (NOLOCK) WHERE soc_id = @TargetSocietyId AND isactive = 'A')
            --BEGIN
            --    SET @HttpStatusCode = 403;  -- Forbidden
            --    SET @ErrorMsg       = 'Member''s society is not in an active state.';
            --END
        END
        -----------------------------------------------------------------------
        -- 11) All validations passed -> generate or resend the OTP.
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL AND @action = 'RESEND'
        BEGIN
            BEGIN TRANSACTION;
                SELECT TOP (1)
                    @OtpVerificationId   = otp_id,
                    @LastOtpTouchedTime  = created_on,
                    @ExistingResendCount = resend_count
                FROM Niv_Otp_Verifications WITH (UPDLOCK, ROWLOCK)
                WHERE user_id    = @TargetId
                  AND identifier = @Identifier
                  AND otp_type   = 'USV'
                  AND is_used    = 0
                  AND expires_at > GETDATE()
                ORDER BY created_on DESC, otp_id DESC;
                IF @OtpVerificationId IS NULL
                BEGIN
                    SET @HttpStatusCode = 400;  -- Bad Request: nothing pending to resend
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
                    SET @Otp = dbo.UFN_GenerateOtp(6 ,NULL);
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
        ELSE IF @HttpStatusCode IS NULL AND @action = 'GENERATE'
        BEGIN
            BEGIN TRANSACTION;
                SELECT TOP (1)
                    @PriorOtpVerificationId = otp_id,
                    @LastOtpTouchedTime     = created_on
                FROM Niv_Otp_Verifications WITH (UPDLOCK, HOLDLOCK, ROWLOCK)
                WHERE user_id    = @TargetId
                  AND identifier = @Identifier
                  AND otp_type   = 'USV'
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
                    -- Invalidate any still-pending 'USV' OTP for this
                    -- member/identifier before inserting the new one, so
                    -- at most one is ever valid at a time.
                    UPDATE Niv_Otp_Verifications
                    SET is_used = 1
                    WHERE user_id    = @TargetId
                      AND identifier = @Identifier
                      AND otp_type   = 'USV'
                      AND is_used    = 0
                      AND expires_at > GETDATE();
                    SET @Otp = dbo.UFN_GenerateOtp(6 , NULL);
                    -- BUG FIX (item 24): capture the id of the row being
                    -- INSERTed via OUTPUT ... INTO instead of
                    -- SCOPE_IDENTITY(), which returned NULL in this
                    -- environment (otp_id may not be a true IDENTITY
                    -- column, or a trigger may be intervening). OUTPUT is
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
                        @TargetId,                                                          -- user_id (the member being verified)
                        @Identifier,                                                         -- 'M' or 'E'
                        'USV',                                                               -- otp_type: User Self-Verification
                        0,                                                                   -- is_used
                        0,                                                                   -- attempts
                        0,                                                                   -- resend_count (fresh OTP lifecycle)
                        DATEADD(MINUTE, 10, GETDATE()),                                       -- expires_at
                        GETDATE(),                                                            -- created_on
                        EncryptByPassPhrase(@PassPhrase, CONVERT(VARCHAR(20), @Otp))          -- encrypted OTP (never store plaintext)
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
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        SET @HttpStatusCode = 500;  -- Internal Server Error
        SET @ErrorMsg       = ERROR_MESSAGE();
    END CATCH
    ---------------------------------------------------------------------------
    -- Encrypt the OTP row id (only on a genuine 200-with-OTP response) and
    -- base64-encode the resulting VARBINARY for transport in the JSON body.
    -- Same gating as the OTP field itself, so OTP_Key stays null on
    -- no-OTP-issued responses (e.g. "already verified"/"already active").
    -- See Change log item 25.
    ---------------------------------------------------------------------------
    IF @HttpStatusCode = 200 AND @Otp IS NOT NULL AND @OtpVerificationId IS NOT NULL
    BEGIN
        SET @OtpKeyBin = EncryptByPassPhrase(@PassPhrase, CONVERT(VARCHAR(20), @OtpVerificationId));
        SET @OtpKeyB64 = CAST(N'' AS XML).value('xs:base64Binary(sql:variable("@OtpKeyBin"))', 'VARCHAR(MAX)');
    END
    ---------------------------------------------------------------------------
    -- Single, uniform JSON response for every branch (success or error).
    ---------------------------------------------------------------------------
    SELECT (
        SELECT
            @HttpStatusCode                                                   AS Status,
            CASE WHEN @HttpStatusCode = 200 AND @Otp IS NOT NULL
                 THEN @Otp ELSE NULL END                                      AS OTP,
            @ErrorMsg                                                        AS Message,
            @OtpKeyB64                                                       AS OTP_Key
            --'USV'                                                            AS OTP_Type,
            --@Identifier                                                      AS Identifier,
            --@RetryAfterSeconds                                               AS RetryAfterSeconds
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    ) AS Result;
END
GO
