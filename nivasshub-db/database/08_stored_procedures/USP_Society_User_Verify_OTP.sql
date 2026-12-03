/****** Object:  StoredProcedure [dbo].[USP_Society_User_Verify_OTP]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  01/09/2026
-- Modified:     Venkata Ramana
-- Modified date:2026-09-01
-- Description:  Verifies a user's mobile or email OTP for a society
--               registration. Confirms the OTP is valid, unused and
--               unexpired, marks the corresponding identifier
--               (mobile/email) as verified, and activates the user
--               once BOTH mobile and email are verified.
--
-- Returns:      A single JSON object (via FOR JSON PATH) with:
--                   statusCode  INT   -- HTTP-style status code
--                   success     BIT   -- 1 = success, 0 = failure
--                   message     VARCHAR -- human readable message
--
-- Change log:
--   2026-09-01  Claude
--     1.  BUG: `SET @OtpKeyBin = ... sql:variable("@otp_key")` referenced
--         a variable (@otp_key) that was never declared/passed. It should
--         decrypt @otp_token (the parameter actually supplied by the
--         caller). Fixed to use @otp_token.
--     2.  BUG: `select ... from Niv_Users where id = 107` used a
--         hard-coded literal user id instead of the user id that was
--         just retrieved from the OTP record (@uid). This meant the
--         procedure always validated/activated user 107 regardless of
--         who the OTP actually belonged to. Fixed to filter on @uid.
--     3.  BUG: `where soc_id = 107` in the subscription-invoice EXISTS
--         check used the same hard-coded literal instead of the @soc_id
--         variable resolved for the actual user. Fixed to use @soc_id.
--     4.  BUG: Redundant/confusing dual identity variables (@uid from
--         the OTP record vs @uuid from the Users lookup) which could
--         diverge. Consolidated to a single @uid used consistently for
--         lookups and updates.
--     5.  BUG: The success message for the email-verification branch
--         incorrectly read "User mobile verified!" (copy/paste from the
--         mobile branch). Fixed to "User email verified!".
--     6.  BUG: When the user was already fully active, the procedure set
--         a 200/"already active" message but then fell through to the
--         final "both verified -> activate" EXISTS check, silently
--         overwriting that message. Restructured the flow so an
--         already-active user short-circuits and returns immediately.
--     7.  BUG: No NULL-safety check on the decrypted @OtpVerificationId
--         before using it to query Niv_Otp_Verifications; an invalid or
--         tampered @otp_token could pass through silently. Added an
--         explicit check that returns 400 when decryption fails.
--     8.  BUG: No transaction handling around the two/three UPDATE
--         statements, so a mid-way failure could leave data in an
--         inconsistent state (e.g. OTP marked used but identifier not
--         marked verified). Wrapped all writes in
--         BEGIN TRAN / COMMIT / ROLLBACK inside TRY/CATCH.
--     9.  BUG: No error handling at all - any runtime error (e.g. a
--         decryption failure, constraint violation) would bubble up as
--         a raw SQL error rather than a controlled JSON response. Added
--         TRY/CATCH with a 500 response on unexpected errors.
--    10.  Old-style comma joins (`FROM a, b WHERE ...`) replaced with
--         explicit ANSI JOIN syntax for clarity and to avoid accidental
--         cross joins.
--    11.  Dead/unused variable @doc_count removed.
--    12.  Response contract changed from "no result set" to a single
--         JSON object (FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) with
--         industry-standard statusCode / success / message fields.
--    13.  HTTP-style status codes applied consistently:
--             400 Bad Request      - missing/invalid input, mismatch
--             403 Forbidden        - caller is not a Super Admin
--             404 Not Found        - OTP / user / society not found
--             409 Conflict         - already verified/used/expired/
--                                     inactive subscription
--             200 OK               - success
--             500 Internal Server  - unhandled/unexpected error
--         (Session-validation codes are passed through as returned by
--         dbo.fn_ValidateAdminSession, since that function owns the
--         semantics of session failures, e.g. 401.)
--    14.  Spelling corrected throughout: "Declained" -> "Declined".
--    15.  Consistent 4-space indentation applied throughout.
--
--   Note on normalization (BCNF):
--     This object is procedural logic, not a table/schema design, so
--     BCNF (a schema-level normal form) does not directly apply to it.
--     No new tables or redundant columns are introduced here. The
--     rewrite does, however, remove a normalization-adjacent bug: the
--     old code re-derived @soc_id/@uid inconsistently (once from the
--     OTP row, once from a hard-coded literal), which is exactly the
--     kind of duplicated/inconsistent-source-of-truth problem
--     normalization guards against. The rewrite now sources @uid once
--     (from Niv_Otp_Verifications) and treats it as the single
--     authoritative key for every subsequent lookup and update. If the
--     underlying tables (Niv_Users, Niv_Society_Registrations,
--     Niv_Subscription_Plans, Niv_Subscription_Invoices) are not
--     already in BCNF, that is a separate schema-design exercise outside
--     the scope of this procedure.
-- =============================================
CREATE PROCEDURE [dbo].[USP_Society_User_Verify_OTP]
    @session_token VARCHAR(MAX),
    @otp_token     VARCHAR(MAX),
    @otp           VARCHAR(20),
    @identifier    VARCHAR(10),
    @otp_type      VARCHAR(20)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT OFF;  -- we manage rollback explicitly in the CATCH block
    -- ---------------------------------------------------------------
    -- Normalize / sanitize inputs
    -- ---------------------------------------------------------------
    SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
    SET @otp            = LTRIM(RTRIM(ISNULL(@otp, '')));
    SET @otp_token       = LTRIM(RTRIM(ISNULL(@otp_token, '')));
    SET @identifier      = LTRIM(RTRIM(ISNULL(@identifier, '')));
    SET @otp_type        = LTRIM(RTRIM(ISNULL(@otp_type, '')));
    -- ---------------------------------------------------------------
    -- Declarations
    -- ---------------------------------------------------------------
    DECLARE @HttpStatus        INT            = NULL;   -- HTTP-style status code returned to caller
    DECLARE @ErrorMsg          VARCHAR(500)   = NULL;
    DECLARE @PassPhrase        VARCHAR(100)   = 'KTS';
    DECLARE @CurrentDateTime   DATETIME       = GETDATE();
    DECLARE @admin_id          BIGINT         = 0;
    DECLARE @internal_id       BIGINT         = NULL;
    DECLARE @RoleName          VARCHAR(50)    = NULL;
    DECLARE @OtpKeyBin         VARBINARY(MAX) = NULL;
    DECLARE @OtpVerificationId BIGINT         = NULL;
    DECLARE @uid               BIGINT         = 0;   -- authoritative user id, sourced once from the OTP record
    DECLARE @soc_id            BIGINT         = 0;
    DECLARE @usr_email_stat    VARCHAR(20);
    DECLARE @user_mob_verified VARCHAR(20);
    DECLARE @user_stat         VARCHAR(10);
    DECLARE @otp_val           VARCHAR(20);
    DECLARE @otp_ident         VARCHAR(10);
    DECLARE @usr_otp_ty        VARCHAR(10);
    DECLARE @usr_otp_id        BIGINT         = 0;
    DECLARE @otp_used          BIGINT         = 0;
    DECLARE @otp_expire_date   DATETIME;
    BEGIN TRY
        -- -----------------------------------------------------------
        -- 1. Required-field validation
        -- -----------------------------------------------------------
        IF @session_token = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorMsg   = 'Invalid session token.';
        END
        ELSE IF @otp = ''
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
        -- -----------------------------------------------------------
        -- 2. Session validation
        -- -----------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT TOP (1)
                   @admin_id    = v.AdminUserId,
                   @internal_id = v.UserId,
                   @RoleName    = v.RoleName,
                   @HttpStatus  = v.ErrorCode,
                   @ErrorMsg    = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDateTime) AS v;
            IF @HttpStatus = 200
                SET @HttpStatus = NULL;   -- session is valid; continue processing
        END
        -- -----------------------------------------------------------
        -- 3. Authorization: caller must be Super Admin
        -- -----------------------------------------------------------
        IF @HttpStatus IS NULL AND @RoleName <> 'SA'
        BEGIN
            SET @HttpStatus = 403;
            SET @ErrorMsg   = 'Action should be performed by SA (Super Admin).';
        END
        -- -----------------------------------------------------------
        -- 4. Decrypt the OTP token to obtain the verification record id
        --    (previously referenced a non-existent @otp_key variable;
        --    now correctly decrypts the @otp_token parameter)
        -- -----------------------------------------------------------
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
        -- -----------------------------------------------------------
        -- 5. Load the OTP record (single authoritative source for @uid)
        -- -----------------------------------------------------------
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
            FROM Niv_Otp_Verifications WITH (NOLOCK)
            WHERE otp_id = @OtpVerificationId;
            IF @usr_otp_id IS NULL OR @usr_otp_id = 0
            BEGIN
                SET @HttpStatus = 404;
                SET @ErrorMsg   = 'OTP not found.';
            END
        END
        -- -----------------------------------------------------------
        -- 6. Load the user record using the OTP's user id (@uid) -
        --    fixes the hard-coded "id = 107" bug
        -- -----------------------------------------------------------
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
        -- -----------------------------------------------------------
        -- 7. Society / subscription validation - fixes hard-coded
        --    "soc_id = 107" bug (now uses @soc_id resolved above)
        -- -----------------------------------------------------------
        IF @HttpStatus IS NULL AND NOT EXISTS (
            SELECT 1
            FROM Niv_Society_Registrations WITH (NOLOCK)
            WHERE soc_id = @soc_id
        )
        BEGIN
            SET @HttpStatus = 404;
            SET @ErrorMsg   = 'User society not found.';
        END
        IF @HttpStatus IS NULL AND NOT EXISTS (
            SELECT 1
            FROM Niv_Society_Registrations r WITH (NOLOCK)
            JOIN Niv_Subscription_Plans p WITH (NOLOCK)
              ON p.subscription_plan_id = r.subscription_pal
            WHERE r.soc_id = @soc_id
              AND p.is_active = 'A'
        )
        BEGIN
            SET @HttpStatus = 409;
            SET @ErrorMsg   = 'Society subscription plan is not active.';
        END
        IF @HttpStatus IS NULL AND NOT EXISTS (
            SELECT 1
            FROM Niv_Society_Registrations r WITH (NOLOCK)
            JOIN Niv_Subscription_Invoices i WITH (NOLOCK)
              ON r.soc_id = i.society_id
            WHERE r.soc_id = @soc_id
              AND @CurrentDateTime BETWEEN i.period_from AND i.period_to
        )
        BEGIN
            SET @HttpStatus = 409;
            SET @ErrorMsg   = 'Society subscription plan has expired.';
        END
        -- -----------------------------------------------------------
        -- 8. Identifier-specific already-verified checks
        -- -----------------------------------------------------------
        IF @HttpStatus IS NULL AND @identifier = 'M' AND @user_mob_verified = 'Y'
        BEGIN
            SET @HttpStatus = 409;
            SET @ErrorMsg   = 'User mobile is already verified.';
        END
        IF @HttpStatus IS NULL AND @identifier = 'E' AND @usr_email_stat = 'Y'
        BEGIN
            SET @HttpStatus = 409;
            SET @ErrorMsg   = 'User email is already verified.';
        END
        -- -----------------------------------------------------------
        -- 9. Already-fully-active user: short-circuit here so this
        --    result cannot be silently overwritten later (bug fix)
        -- -----------------------------------------------------------
        IF @HttpStatus IS NULL AND @user_stat = 'A'
        BEGIN
            SET @HttpStatus = 200;
            SET @ErrorMsg   = 'User is already in an active state.';
        END
        -- -----------------------------------------------------------
        -- 10. OTP match validation
        -- -----------------------------------------------------------
        IF @HttpStatus IS NULL AND @identifier <> @otp_ident
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorMsg   = 'Process declined - identifier mismatch.';
        END
        IF @HttpStatus IS NULL AND @otp_type <> @usr_otp_ty
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorMsg   = 'Process declined - OTP type mismatch.';
        END
        IF @HttpStatus IS NULL AND @otp_used <> 0
        BEGIN
            SET @HttpStatus = 409;
            SET @ErrorMsg   = 'OTP has already been used.';
        END
        IF @HttpStatus IS NULL AND @otp_expire_date < @CurrentDateTime
        BEGIN
            SET @HttpStatus = 409;
            SET @ErrorMsg   = 'OTP has expired.';
        END
        IF @HttpStatus IS NULL AND @otp <> @otp_val
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorMsg   = 'Invalid OTP.';
        END
        -- -----------------------------------------------------------
        -- 11. All checks passed - perform the writes inside a
        --     transaction so partial updates cannot occur
        -- -----------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            BEGIN TRANSACTION;
                UPDATE Niv_Otp_Verifications WITH (ROWLOCK)
                SET is_used = 1
                WHERE otp_id = @OtpVerificationId;
                IF @identifier = 'M'
                BEGIN
                    UPDATE Niv_Users WITH (ROWLOCK)
                    SET mobile_verified = 'Y'
                    WHERE id = @uid;
                    SET @HttpStatus = 200;
                    SET @ErrorMsg   = 'User mobile verified.';
                END
                ELSE IF @identifier = 'E'
                BEGIN
                    UPDATE Niv_Users WITH (ROWLOCK)
                    SET email_verified = 'Y'
                    WHERE id = @uid;
                    -- Bug fix: this previously said "User mobile verified!"
                    SET @HttpStatus = 200;
                    SET @ErrorMsg   = 'User email verified.';
                END
                IF EXISTS (
                    SELECT 1
                    FROM Niv_Users WITH (NOLOCK)
                    WHERE id = @uid
                      AND mobile_verified = 'Y'
                      AND email_verified  = 'Y'
                )
                BEGIN
                    UPDATE Niv_Users WITH (ROWLOCK)
                    SET isactive = 'A'
                    WHERE id = @uid;
                    SET @HttpStatus = 200;
                    SET @ErrorMsg   = 'Both mobile and email are verified - user activated.';
                END
            COMMIT TRANSACTION;
        END
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        SET @HttpStatus = 500;
        SET @ErrorMsg   = 'An unexpected error occurred: ' + ERROR_MESSAGE();
    END CATCH
    -- ---------------------------------------------------------------
    -- 12. Single JSON response contract
    -- ---------------------------------------------------------------
    SELECT
        @HttpStatus AS statusCode,
        CAST(CASE WHEN @HttpStatus = 200 THEN 1 ELSE 0 END AS BIT) AS success,
        @ErrorMsg AS message
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
END
GO
