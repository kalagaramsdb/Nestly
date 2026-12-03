/****** Object:  StoredProcedure [dbo].[USP_Admin_Forget_Password_Umail_Check]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================================================
-- One-time schema pre-requisite for this revision (run once, before
-- deploying the procedure below):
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
-- This column tracks how many times a given pending OTP row has been
-- resent, independent of created_on (which is overwritten on every
-- resend and therefore cannot be used to count history, only recency).
-- =============================================================================
-- =============================================================================
-- Procedure   : USP_Forget_Password_Umail_Check
-- Author      : Venkatesh Battina
-- Verified By : Venkata Ramana
-- Created     : 2026-08-13
-- Modified    : 2026-08-13 - Bug fixes, redundancy removal, try/catch,
--               transaction handling, HTTP status codes, OTP handling
--               (see change log below)
-- Modified    : 2026-08-13 - Added @action parameter (NULL = generate,
--               'RESEND' = resend existing OTP)
-- Modified    : 2026-08-13 - Modified By: Venkata Ramana
--               Hardened the RESEND branch with a cooldown, a per-OTP
--               resend cap, and proper 429 responses (see change log
--               items 10-13 below).
-- Modified    : 2026-08-13 - Reviewed & hardened (see change log items
--               14-19 below): GENERATE was completely unthrottled
--               (bypassed the RESEND cooldown/cap entirely), the
--               RESEND cooldown/cap check had a read-then-write race
--               under concurrency, stale pending OTPs were never
--               invalidated by a new GENERATE, and two TOP(1) selects
--               lacked deterministic ordering.
--
-- Purpose     : Validates an e-mail/mobile identifier supplied on the
--               "Forgot Password" screen, confirms the linked admin
--               account (and its role/society) is active, and — if
--               everything checks out — generates/resends a one-time
--               password (OTP) for verification.
--
-- Parameters  : @umail            - Email address or mobile number used
--                                   to identify the account
--               @mob_country_code - Mobile country code; required only
--                                   when @umail resolves to a mobile
--                                   number
--               @action           - NULL / 'GENERATE' (default): create
--                                   a brand-new OTP and store it as a
--                                   new verification row, invalidating
--                                   any still-pending OTPs for the same
--                                   user first. Subject to the same
--                                   cooldown as RESEND (429 if called
--                                   too soon).
--                                   'RESEND': reuse (regenerate value on)
--                                   the most recent, unused, unexpired
--                                   'FP' OTP row for this user instead
--                                   of inserting a new row, subject to:
--                                     - a minimum cooldown between
--                                       resends (429 if called too soon,
--                                       with RetryAfterSeconds telling
--                                       the caller how long to wait), and
--                                     - a maximum number of resends per
--                                       pending OTP (429 once exhausted;
--                                       caller must call GENERATE again).
--                                   If no pending OTP exists, returns 400
--                                   and asks the caller to request a new
--                                   OTP first.
--
-- Returns     : A single JSON object with at least a Status field holding
--               an HTTP-style status code:
--                   200 - OTP generated/resent and shared successfully
--                   400 - Bad request (missing identifier / country code /
--                         invalid @action / nothing to resend)
--                   401 - Unauthorized (mobile / country code mismatch)
--                   403 - Forbidden (not admin / inactive role / inactive
--                         society)
--                   404 - Not Found (no matching user)
--                   429 - Too Many Requests (GENERATE or RESEND requested
--                         before the cooldown elapsed, or the per-OTP
--                         resend cap was exhausted)
--                   500 - Unexpected server error (see Message for detail)
--
--               { "Status": <http-style code>, "OTP": <otp or null>,
--                 "FP_Token": <encrypted user id or null>,
--                 "Message": <human readable message>,
--                 "RetryAfterSeconds": <seconds to wait before the next
--                                       attempt, or null> }
--
-- Change log (bug fixes applied across revisions)
--   1. Fixed operator-precedence bug: "... OR ... AND isactive = 'A'"
--      let an inactive user be matched via mobile number, because AND
--      binds tighter than OR. Parenthesised the OR to fix it.
--   2. Added proper short-circuit validation flow (via @HttpStatusCode
--      IS NULL guards) so an OTP is never generated once any prior
--      validation has failed — previously all checks ran to completion
--      regardless of earlier errors.
--   3. Fixed inverted guard logic: checks such as admin/role/society
--      activity previously only ran when @ErrorMsg was already NOT
--      NULL (i.e. only after a failure), instead of only when no
--      failure had occurred yet.
--   4. Removed redundant, repeated decryption of the mobile/email
--      columns (previously decrypted 3-4 separate times across the
--      procedure); the user row is now fetched and decrypted once and
--      the values reused everywhere else.
--   5. Wrapped the write path in BEGIN TRY/CATCH with BEGIN
--      TRANSACTION/COMMIT/ROLLBACK and SET XACT_ABORT ON, so a failure
--      mid-insert cannot leave a partial/inconsistent state.
--   6. Replaced the hard-coded 401 on every failure path with
--      appropriate HTTP-style status codes (400/401/403/404/500).
--   7. Corrected spelling/wording ("Successsfully" -> "Successfully";
--      misleading "provide the email or password" message corrected
--      since there is no password parameter here).
--   8. Added explicit type conversions/literals (DATEADD int literal
--      instead of string '10'; EncryptByPassPhrase inputs explicitly
--      cast to VARCHAR) to avoid relying on implicit conversion.
--   9. Added @action parameter: NULL/'GENERATE' inserts a new OTP row
--      (previous behavior, unchanged); 'RESEND' regenerates the OTP
--      value on the most recent pending row instead of creating a
--      duplicate row. Invalid @action values return 400. A RESEND with
--      no pending OTP to resend returns 400.
--
--   -- 2026-08-13 revision, Modified By: Venkata Ramana --------------------
--   10. RESEND COOLDOWN (429): RESEND now reads the pending row's
--       created_on (last resend/generation time) BEFORE updating it and
--       rejects the call with HTTP 429 if less than
--       @ResendCooldownSeconds has elapsed. RetryAfterSeconds is
--       returned so the client can drive a disabled/countdown "Resend"
--       button correctly instead of guessing.
--   11. PER-OTP RESEND CAP (429): Added resend_count on
--       Niv_Otp_Verifications. Each successful RESEND increments it;
--       once it reaches @MaxResendAttempts, further RESEND calls for
--       that same pending OTP are rejected with 429 and the caller is
--       told to call GENERATE for a fresh OTP.
--   12. resend_count IS RESET ON GENERATE: a brand-new GENERATE call
--       creates a new row with resend_count = 0 by column default.
--   13. Both checks originally ran BEFORE the pending-OTP row was
--       mutated, inside the existing TRY/CATCH + transaction.
--   -------------------------------------------------------------------
--
--   -- 2026-08-13 review pass -------------------------------------------
--   14. GENERATE WAS COMPLETELY UNTHROTTLED (bug): the cooldown/cap
--       added in items 10-11 only covered @action = 'RESEND'. A caller
--       could bypass all throttling simply by always calling GENERATE
--       instead of RESEND, defeating the point of the throttle
--       entirely (OTP/SMS/email-bombing vector). GENERATE now performs
--       the same cooldown check (@ResendCooldownSeconds), based on the
--       most recent still-pending FP OTP for the user, and returns 429
--       with RetryAfterSeconds if called too soon.
--   15. STALE OTPs NEVER INVALIDATED (bug): GENERATE always inserted a
--       brand-new row without touching any previous pending row, so
--       multiple unused/unexpired OTPs could be simultaneously valid
--       for the same user (e.g. one left over from before a resend cap
--       was hit, plus a fresh one). GENERATE now marks all previously
--       pending FP rows for the user as is_used = 1 in the same
--       transaction, immediately before inserting the new row, so at
--       most one FP OTP is ever valid at a time.
--   16. RESEND COOLDOWN/CAP CHECK HAD A TOCTOU RACE (bug): the check
--       previously read the pending row WITH (NOLOCK) and outside any
--       transaction, then updated it later — two concurrent RESEND
--       calls could both read the same pre-update snapshot and both
--       pass the cooldown/cap check before either UPDATE committed,
--       silently defeating the cap. The read now happens WITH
--       (UPDLOCK, ROWLOCK) inside the same transaction as the update,
--       so a second concurrent call blocks until the first commits (or
--       rolls back) and then re-evaluates against fresh state. The
--       same locking pattern is applied to GENERATE's cooldown check.
--   17. TOP (1) ... ORDER BY created_on DESC had no tiebreaker (bug):
--       if two rows for the same user ever shared a created_on value,
--       which one was picked was nondeterministic. Added otp_id DESC
--       as a secondary sort key.
--   18. User-lookup TOP (1) had no ORDER BY at all (bug): added
--       ORDER BY id for deterministic row selection.
--   -------------------------------------------------------------------
--
-- Notes       :
--   * The user row is fetched and decrypted exactly once and the
--     decrypted values are reused everywhere else, instead of
--     re-scanning/re-decrypting the table multiple times.
--   * OTP is stored via EncryptByPassPhrase (reversible), consistent
--     with FP_Token, so it can be decrypted for comparison downstream.
--   * Resend/generate throttling constants (@ResendCooldownSeconds,
--     @MaxResendAttempts) are declared as local variables near the top
--     of the procedure for easy tuning; promote them to a config table
--     if per-tenant limits are ever required.
--   * The user lookup in step 2 still decrypts mobile_number/email for
--     every active row, since EncryptByPassPhrase is non-deterministic
--     and therefore cannot be indexed. No indexed lookup table is used
--     for this revision (evaluated and intentionally skipped).
-- =============================================================================
CREATE PROCEDURE [dbo].[USP_Admin_Forget_Password_Umail_Check]
    @umail              VARCHAR(500),
    @action             VARCHAR(20) = NULL,
    @mob_country_code   VARCHAR(20) = NULL
    
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;   -- guarantees the transaction is fully rolled back on any error
    ---------------------------------------------------------------------------
    -- Local variables
    ---------------------------------------------------------------------------
    DECLARE @ErrorMsg          VARCHAR(500) = NULL;
    DECLARE @HttpStatusCode    INT          = NULL;   -- HTTP-style status code returned to caller
    DECLARE @PassPhrase        VARCHAR(100) = 'KTS';  -- symmetric key used for column encryption
    DECLARE @Identifier        VARCHAR(20)  = NULL;   -- 'M' = matched via mobile, 'E' = matched via email
    DECLARE @Otp               VARCHAR(10)  = NULL;
    DECLARE @UserId            BIGINT       = 0;
    DECLARE @RoleId            BIGINT       = 0;
    DECLARE @SocietyId         BIGINT       = 0;
    DECLARE @AdminUserId       BIGINT       = 0;
    DECLARE @DecryptedMobile   VARCHAR(500) = NULL;
    DECLARE @DecryptedMobileCC VARCHAR(20)  = NULL;
    DECLARE @DecryptedEmail    VARCHAR(500) = NULL;
    DECLARE @OtpVerificationId BIGINT       = NULL;   -- existing row to update, for RESEND
    -- ---- Resend / generate tuning knobs ----
    DECLARE @ResendCooldownSeconds INT = 30;   -- min. gap between two RESEND/GENERATE calls
    DECLARE @MaxResendAttempts     INT = 5;    -- max RESEND calls allowed per pending OTP
    DECLARE @LastOtpTouchedTime    DATETIME = NULL;  -- created_on of the pending row, pre-update
    DECLARE @ExistingResendCount   INT      = 0;
    DECLARE @RetryAfterSeconds     INT      = NULL;
    ---------------------------------------------------------------------------
    -- Input sanitisation
    ---------------------------------------------------------------------------
    SET @umail            = LTRIM(RTRIM(ISNULL(@umail, '')));
    SET @mob_country_code = NULLIF(LTRIM(RTRIM(ISNULL(@mob_country_code, ''))), '');
    SET @action            = UPPER(NULLIF(LTRIM(RTRIM(ISNULL(@action, ''))), ''));
    IF @action IS NULL
        SET @action = 'GENERATE';
    BEGIN TRY
        -----------------------------------------------------------------------
        -- 0) @action must be a recognised value
        -----------------------------------------------------------------------
        IF @action NOT IN ('GENERATE', 'RESEND')
        BEGIN
            SET @HttpStatusCode = 400;  -- Bad Request
            SET @ErrorMsg       = 'Invalid action. Expected GENERATE or RESEND.';
        END
        -----------------------------------------------------------------------
        -- 1) Identifier must be supplied
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL AND @umail = ''
        BEGIN
            SET @HttpStatusCode = 400;  -- Bad Request
            SET @ErrorMsg       = 'Please provide the registered email address or mobile number.';
        END
        -----------------------------------------------------------------------
        -- 2) Locate the user (single pass, decrypt once).
        --    BUG FIX (#1): original WHERE clause was
        --        mobile = @umail OR email = @umail AND isactive = 'A'
        --    Because AND binds tighter than OR, isactive = 'A' only ever
        --    applied to the e-mail branch, letting an INACTIVE user be
        --    matched via mobile number. Parentheses fix this.
        --    BUG FIX (#18): added ORDER BY for deterministic TOP(1)
        --    selection.
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL
        BEGIN
            SELECT TOP (1)
                @UserId            = id,
                @DecryptedMobile   = CONVERT(VARCHAR(500), DecryptByPassPhrase(@PassPhrase, mobile_number)),
                @DecryptedMobileCC = mobile_country_code,
                @DecryptedEmail    = CONVERT(VARCHAR(500), DecryptByPassPhrase(@PassPhrase, email))
            FROM Niv_Users WITH (NOLOCK)
            WHERE isactive = 'A'
              AND (
                        CONVERT(VARCHAR(500), DecryptByPassPhrase(@PassPhrase, mobile_number)) = @umail
                    OR  CONVERT(VARCHAR(500), DecryptByPassPhrase(@PassPhrase, email))          = @umail
                  )
            ORDER BY id;
            IF @UserId IS NULL OR @UserId = 0
            BEGIN
                SET @UserId         = 0;
                SET @HttpStatusCode = 404;  -- Not Found
                SET @ErrorMsg       = 'User not found.';
            END
        END
        -----------------------------------------------------------------------
        -- 3) User must have an active admin record
        --    BUG FIX (#3): original condition was "IF @ErrorMsg IS NOT NULL ..."
        --    which only ran this check when an error already existed —
        --    the exact opposite of the intended short-circuit guard.
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL
        BEGIN
            SELECT
                @AdminUserId = admin_user_id,
                @RoleId      = role_id,
                @SocietyId   = society_id
            FROM Niv_Admin_Users WITH (NOLOCK)
            WHERE user_id   = @UserId
              AND is_active = 'A';
            IF @AdminUserId IS NULL OR @AdminUserId = 0
            BEGIN
                SET @HttpStatusCode = 403;  -- Forbidden: valid user, but not an admin
                SET @ErrorMsg       = 'User is not an administrator.';
            END
        END
        -----------------------------------------------------------------------
        -- 4) Role must be active
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL
           AND NOT EXISTS (SELECT 1 FROM Niv_Roles WITH (NOLOCK) WHERE role_id = @RoleId AND isactive = 'A')
        BEGIN
            SET @HttpStatusCode = 403;  -- Forbidden
            SET @ErrorMsg       = 'User role is not active.';
        END
        -----------------------------------------------------------------------
        -- 5) Society must be active
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL
           AND NOT EXISTS (SELECT 1 FROM Niv_Society_Registrations WITH (NOLOCK) WHERE soc_id = @SocietyId AND isactive = 'A')
        BEGIN
            SET @HttpStatusCode = 403;  -- Forbidden
            SET @ErrorMsg       = 'User society is not active.';
        END
        -----------------------------------------------------------------------
        -- 6) If the identifier matched the MOBILE NUMBER, the country code
        --    is mandatory and must match.
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL AND @DecryptedMobile = @umail
        BEGIN
            SET @Identifier = 'M';
            IF @mob_country_code IS NULL
            BEGIN
                SET @HttpStatusCode = 400;  -- Bad Request
                SET @ErrorMsg       = 'Please provide the mobile country code.';
            END
            ELSE IF @DecryptedMobileCC <> @mob_country_code
            BEGIN
                SET @HttpStatusCode = 401;  -- Unauthorized: identity mismatch
                SET @ErrorMsg       = 'Invalid user.';
            END
        END
        ELSE IF @HttpStatusCode IS NULL
        BEGIN
            SET @Identifier = 'E';
        END
        -----------------------------------------------------------------------
        -- 7) All validations passed -> generate or resend the OTP
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL AND @action = 'RESEND'
        BEGIN
            BEGIN TRANSACTION;
                -- 7a) Lock and read the most recent pending (unused,
                --     unexpired) FP OTP for this user up front, inside the
                --     transaction, WITH (UPDLOCK, ROWLOCK).
                --     BUG FIX (#16): previously this read used NOLOCK
                --     outside any transaction and the row was only locked
                --     later, at UPDATE time. That gap let two concurrent
                --     RESEND calls both read the same pre-update
                --     created_on/resend_count and both pass the
                --     cooldown/cap checks, before either UPDATE committed
                --     — silently defeating the resend cap. Taking
                --     UPDLOCK here means a second concurrent call blocks
                --     until this transaction commits or rolls back, then
                --     re-reads fresh state.
                --     BUG FIX (#17): added otp_id DESC tiebreaker.
                SELECT TOP (1)
                    @OtpVerificationId   = otp_id,
                    @LastOtpTouchedTime  = created_on,
                    @ExistingResendCount = resend_count
                FROM Niv_Otp_Verifications WITH (UPDLOCK, ROWLOCK)
                WHERE user_id     = @UserId
                  AND otp_type    = 'FP'
                  AND is_used     = 0
                  AND expires_at  > GETDATE()
                ORDER BY created_on DESC, otp_id DESC;
                IF @OtpVerificationId IS NULL
                BEGIN
                    SET @HttpStatusCode = 400;  -- Bad Request: nothing pending to resend
                    SET @ErrorMsg       = 'No pending OTP request found to resend. Please request a new OTP.';
                END
                -- 7b) Cooldown: reject if the pending OTP was created/last
                --     resent less than @ResendCooldownSeconds ago.
                ELSE IF DATEDIFF(SECOND, @LastOtpTouchedTime, GETDATE()) < @ResendCooldownSeconds
                BEGIN
                    SET @RetryAfterSeconds = @ResendCooldownSeconds
                                              - DATEDIFF(SECOND, @LastOtpTouchedTime, GETDATE());
                    SET @HttpStatusCode    = 429;  -- Too Many Requests
                    SET @ErrorMsg          = 'Please wait ' + CONVERT(VARCHAR(10), @RetryAfterSeconds)
                                              + ' second(s) before requesting another resend.';
                END
                -- 7c) Per-OTP resend cap: reject once this pending OTP has
                --     already been resent @MaxResendAttempts times.
                ELSE IF @ExistingResendCount >= @MaxResendAttempts
                BEGIN
                    SET @HttpStatusCode = 429;  -- Too Many Requests
                    SET @ErrorMsg       = 'Too many resend attempts for this OTP. Please request a new OTP.';
                END
                -- 7d) Throttling passed -> regenerate the value on the
                --     existing (already locked) row.
                ELSE
                BEGIN
                    SET @Otp = dbo.UFN_GenerateOtp(6, NULL);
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
                -- 7e) BUG FIX (#14): GENERATE previously had NO throttling
                --     at all, so a caller could bypass the RESEND
                --     cooldown/cap entirely just by always calling
                --     GENERATE. Apply the same cooldown here, keyed off
                --     the most recent still-pending FP OTP for this user.
                --     WITH (UPDLOCK, HOLDLOCK, ROWLOCK) serializes
                --     concurrent GENERATE/RESEND calls for the same user
                --     (fixes the same class of race as #16).
                SELECT TOP (1)
                    @OtpVerificationId  = otp_id,
                    @LastOtpTouchedTime = created_on
                FROM Niv_Otp_Verifications WITH (UPDLOCK, HOLDLOCK, ROWLOCK)
                WHERE user_id     = @UserId
                  AND otp_type    = 'FP'
                  AND is_used     = 0
                  AND expires_at  > GETDATE()
                ORDER BY created_on DESC, otp_id DESC;
                IF @OtpVerificationId IS NOT NULL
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
                    -- BUG FIX (#15): invalidate any still-pending FP OTPs
                    -- for this user before inserting the new one, so at
                    -- most one FP OTP is ever valid at a time (previously
                    -- a fresh GENERATE could leave an older pending OTP
                    -- from before a resend-cap exhaustion still usable).
                    UPDATE Niv_Otp_Verifications
                    SET is_used = 1
                    WHERE user_id     = @UserId
                      AND otp_type    = 'FP'
                      AND is_used     = 0
                      AND expires_at  > GETDATE();
                    SET @Otp = dbo.UFN_GenerateOtp(6, NULL);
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
                    VALUES
                    (
                        @UserId,                                                              -- user_id
                        @Identifier,                                                           -- 'M' or 'E'
                        'FP',                                                                  -- otp_type: Forgot Password
                        0,                                                                     -- is_used
                        0,                                                                     -- attempts
                        0,                                                                     -- resend_count (fresh OTP lifecycle)
                        DATEADD(MINUTE, 10, GETDATE()),                                         -- expires_at (int literal, not string)
                        GETDATE(),                                                              -- created_on
                        EncryptByPassPhrase(@PassPhrase, CONVERT(VARCHAR(20), @Otp))            -- encrypted OTP (never store plaintext)
                    );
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
    -- Single, uniform JSON response for every branch (success or error)
    -- RetryAfterSeconds tells the caller exactly how long to wait before
    -- the next GENERATE/RESEND attempt on a 429; it is null otherwise.
    ---------------------------------------------------------------------------
    SELECT (
        SELECT
            @HttpStatusCode                                                    AS Status,
            CASE WHEN @HttpStatusCode = 200 THEN @Otp ELSE NULL END            AS OTP,
            CASE WHEN @HttpStatusCode = 200
                 THEN EncryptByPassPhrase(@PassPhrase, CONVERT(VARCHAR(20), @UserId))
                 ELSE NULL END                                                 AS FP_Token,
            @ErrorMsg                                                         AS Message,
            'FP' as OTP_Type,
            @Identifier as Identifier,
            @RetryAfterSeconds                                                AS RetryAfterSeconds
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    ) AS Result;
END
GO
