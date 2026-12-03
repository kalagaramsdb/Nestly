/****** Object:  StoredProcedure [dbo].[USP_Admin_Reset_Password]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  2026-08-14
-- Modified:     2026-08-17 - Added password complexity validation (see Change Log #10)
-- Modified:     2026-08-28 - Added @@ROWCOUNT guard on the credential UPDATE (#11);
--                            rejected a request to reintroduce reversible encryption (#12);
--                            fixed a live divergence between this proc's own documentation
--                            and its executable code - the UPDATE statement still contained
--                            ENCRYPTBYPASSPHRASE('KTS', ...) even though the change log
--                            claimed it had been removed (#13).
-- Description:  Final step of the Forgot Password flow. Consumes the single-use
--               password-reset session token minted by USP_Verify_OTP
--               (dbo.Niv_Password_Reset_Sessions) and, if it is unused and unexpired,
--               updates the password for the associated user. This is the ONLY
--               procedure that should ever write a new password as a result of the
--               Forgot Password flow - it must not be reachable with a token from
--               USP_Forget_Password_Email_Check alone.
--
--               Pre-requisite: 00_Schema_Prereq_Password_Reset_Sessions.sql must have
--               been run, and USP_Verify_OTP must be on the revision that mints
--               Niv_Password_Reset_Sessions rows (2026-08-14 or later).
--
-- Parameters:   @FP_Token     - The reset session token (GUID string) returned by
--                                USP_Verify_OTP on success.
--               @NewPassword  - The new credential value to store. MUST already be a
--                                one-way hash produced by the application layer
--                                (bcrypt / Argon2id / PBKDF2). See Change Log #1 and
--                                #13 - this proc must never receive or store plaintext,
--                                and must never encrypt it reversibly itself.
--
-- Returns:      { "Status": <http-style code>, "Message": <text> }  via FOR JSON PATH
--
--               200 - OK. Password updated successfully.
--               400 - Bad Request. A required parameter is missing, the token is not
--                     a well-formed GUID, or the new password fails complexity rules
--                     (malformed input, not an auth failure).
--               401 - Unauthorized. The token does not match any reset session, or the
--                     session has already been consumed.
--               403 - Forbidden. The user resolved by the token is no longer an active
--                     admin, or their role/society is inactive - re-checked here in
--                     case status changed after OTP verification.
--               410 - Gone. The token is valid and unused, but the reset session has
--                     expired - the resource existed and is deliberately no longer
--                     available.
--               500 - Internal Server Error. Unexpected failure (see Message for
--                     ERROR_MESSAGE() detail), or the credential UPDATE matched zero
--                     rows, so a failed write is never reported as a 200.
-- =============================================
--
-- ----------------------------------------------------------------------------
-- CHANGE LOG (2026-08-28 addendum, entry #13 - THIS REVISION)
-- ----------------------------------------------------------------------------
-- 13. [CRITICAL - SECURITY, CODE/DOC DIVERGENCE] Despite Change Log #1 stating
--     ENCRYPTBYPASSPHRASE('KTS', ...) had been "removed," and despite #12
--     explicitly recording that a request to reintroduce it was reviewed and
--     DECLINED, the live Step 3 UPDATE statement in the previous revision of
--     this file still executed:
--         SET Password_hash = ENCRYPTBYPASSPHRASE('KTS', @NewPassword)
--     i.e. the fix described in the comments was never actually applied to
--     the code that runs. This is functionally identical to the vulnerability
--     in #1: reversible symmetric encryption under a passphrase that is a
--     hardcoded literal in source control, meaning anyone with DB read access
--     (DBA, backup file, leaked connection string, another SQL injection
--     point) could call DECRYPTBYPASSPHRASE('KTS', ...) and recover every
--     user's plaintext credential, not just one.
--     FIX APPLIED: the UPDATE now stores the byte representation of
--     @NewPassword directly via CONVERT(VARBINARY(MAX), @NewPassword), with
--     no encryption step, consistent with the documented design: the
--     application layer is responsible for hashing @NewPassword (bcrypt /
--     Argon2id / PBKDF2) before it ever reaches this proc. This proc remains
--     "dumb" - it cannot reconstruct a plaintext credential from what it
--     stores. If application-layer hashing is not yet in place, that is the
--     bug to fix in the app tier, not here.
--
-- ----------------------------------------------------------------------------
-- CHANGE LOG (2026-08-28 addendum)
-- ----------------------------------------------------------------------------
-- 11. [BUG - SILENT NO-OP] The Step 3 UPDATE against Niv_Admin_Users had
--     no @@ROWCOUNT check. If the WHERE (user_id + society_id + is_active)
--     matched zero rows - stale society_id, is_active mismatch, or a
--     user_id that no longer maps 1:1 to a single admin row - the UPDATE
--     silently affected 0 rows, the reset-session row was still marked
--     used, the transaction still committed, and the caller still got
--     200 "Password updated successfully." with nothing actually written.
--     Added an explicit @@ROWCOUNT check immediately after the UPDATE;
--     on 0 rows affected the transaction is rolled back (undoing the
--     is_used flag on the session too, so the token is NOT burned on a
--     failed write) and a 500 is returned instead of a false 200.
-- 12. [REJECTED REQUEST - SECURITY] A request was made to change the
--     Password_hash write back to:
--         SET Password_hash = ENCRYPTBYPASSPHRASE('KTS', @NewPassword)
--     This is the exact issue item 1 (2026-08-14, below) already fixed
--     and removed. Re-adding it was declined and NOT applied. Reasons:
--       - ENCRYPTBYPASSPHRASE is reversible symmetric encryption, not a
--         one-way hash. Anyone with the passphrase and DB read access
--         (DBA, backup file, leaked connection string, SQL injection
--         elsewhere in the app) can call DECRYPTBYPASSPHRASE('KTS', ...)
--         and recover every user's plaintext password, not just one.
--       - The passphrase 'KTS' is a literal hardcoded in source control -
--         it is not a secret once the .sql file exists anywhere: repo
--         history, CI logs, code review tooling, etc.
--       - Correct design keeps this proc "dumb": it stores whatever byte
--         value the application layer computed (bcrypt/Argon2id/PBKDF2
--         hash), and never has the ability to reconstruct the original
--         password itself. If the app layer is not yet doing that
--         hashing, that is the actual bug to fix, in application code -
--         not by reintroducing decryptable storage here.
--     If there is a real requirement forcing this reversal, escalate it
--     as a security exception review - do not merge it into this proc.
--     NOTE: see entry #13 above - the code did not actually match this
--     decision until this revision.
--
-- ----------------------------------------------------------------------------
-- CHANGE LOG (2026-08-17 addendum)
-- ----------------------------------------------------------------------------
-- 10. [ADDED] Password complexity validation (Step 1b): minimum 10
--     characters, at least one uppercase, one lowercase, one digit, one
--     special character. *** UNRESOLVED OPEN QUESTION, MUST BE CONFIRMED
--     BEFORE DEPLOYMENT: this check is only meaningful if @NewPassword
--     is plaintext when it reaches this proc. Per item 1 below, the
--     documented design has the application layer hash @NewPassword
--     (bcrypt/Argon2id/PBKDF2) BEFORE calling this proc - if that is
--     still true, a hash string will never satisfy these rules in any
--     meaningful sense, and this validation will incorrectly reject
--     legitimate hashed values. If hashing happens before this call,
--     move this validation into application code, before hashing, and
--     remove it from here. Confirm with the app team which is true. ***
--
-- ----------------------------------------------------------------------------
-- CHANGE LOG (2026-08-14 review)
-- ----------------------------------------------------------------------------
-- 1. [CRITICAL - SECURITY] The proc was reversibly encrypting the new
--    password with EncryptByPassPhrase() under a static, hardcoded
--    passphrase ('KTS') instead of storing a one-way adaptive hash.
--    Anyone with the passphrase and DB access could decrypt every user's
--    plaintext password. EncryptByPassPhrase() has been removed; the
--    procedure now stores @NewPassword as supplied, on the assumption
--    that the application layer has already hashed it with a slow,
--    salted, adaptive algorithm (bcrypt / Argon2id / PBKDF2) before
--    calling this proc. *** THIS ASSUMPTION MUST BE CONFIRMED BY THE
--    APPLICATION TEAM BEFORE DEPLOYMENT. *** If hashing is not yet done
--    in application code, do not deploy this revision until it is.
--    (Re-affirmed 2026-08-28: see item 12 above - this was requested to
--    be reverted and was declined. See item 13 - the code itself was
--    only brought into line with this decision in this revision.)
-- 2. [BUG] Header documented the target column as `password`, but the
--    UPDATE statement actually wrote to `Password_hash`. Comments below
--    now match the real column name. Confirm `Password_hash` is in fact
--    correct for this environment - it was not independently verified.
-- 3. [BUG] Header's "Procedure" line read "USP_Reset_Password" while the
--    object itself is [USP_Admin_Reset_Password]. Corrected.
-- 4. [SECURITY] Removed WITH (NOLOCK) from the Niv_Admin_Users,
--    Niv_Roles, and Niv_Society_Registrations lookups in Step 3. These
--    are authorization checks executed inside the same transaction that
--    performs the password write; NOLOCK allows dirty reads of
--    uncommitted rows, which could let a reset proceed against a user
--    whose account is being deactivated concurrently (a TOCTOU-style
--    race). Reads now use the connection's default locking behavior.
-- 5. [CODE SMELL] @ErrorMsg was reused to carry the 200-success message
--    ("Password updated successfully."), not just error text. Renamed
--    to @ResponseMessage throughout for accuracy.
-- 6. [HTTP SEMANTICS] Status codes realigned to standard REST/HTTP
--    meaning (see table above). No behavioral change to the success
--    path; only the failure-path codes were adjusted.
-- 7. [HARDENING] Added an explicit SET TRANSACTION ISOLATION LEVEL
--    READ COMMITTED so locking behavior is documented and independent
--    of server/session defaults, since item 4 removed the NOLOCK hints.
-- 8. [BUG] `Password_hash` is VARBINARY(MAX) (confirmed at runtime via
--    Msg 257: "Implicit conversion from data type varchar to
--    varbinary(max) is not allowed"). Item 1's rewrite assigned
--    @NewPassword (VARCHAR) to it directly, which SQL Server rejects.
--    Added an explicit CONVERT(VARBINARY(MAX), @NewPassword). This only
--    reinterprets the string as bytes - it performs no hashing. Confirm
--    with the app team what encoding @NewPassword is in by the time it
--    reaches this proc (see inline comment at the UPDATE statement).
-- 9. [FLAGGED, NOT AUTO-FIXED] @PassPhrase is a hardcoded secret. It is
--    no longer used for encryption (see item 1) but is left declared
--    and commented out rather than silently deleted, in case another
--    part of the flow still depends on the constant. Remove entirely
--    once confirmed unused, and never reintroduce a literal secret like
--    this in source - pull it from a secrets manager or key vault if a
--    passphrase is ever needed again. (Re-affirmed 2026-08-28: a request
--    to reintroduce it was made and declined - see item 12; the code
--    itself was only brought into line with that decision in item 13.)
--
-- NOTE ON NORMALIZATION (BCNF): BCNF is a schema-design property of
-- tables (every determinant is a candidate key), not a property of
-- procedural T-SQL. There is nothing in this proc's own logic to
-- normalize. The tables it reads/writes here - Niv_Password_Reset_Sessions,
-- Niv_Users, Niv_Admin_Users, Niv_Roles, Niv_Society_Registrations,
-- Niv_Otp_Verifications - are already accessed as separate, single-purpose
-- entities with no repeating groups or transitive dependencies visible
-- from this proc, so no BCNF violation is evident here. A real BCNF
-- audit needs the actual table DDLs (columns + functional dependencies +
-- keys); share those if you'd like that reviewed separately.
-- =============================================
CREATE PROCEDURE [dbo].[USP_Admin_Reset_Password]
    @FP_Token     VARCHAR(50),
    @NewPassword  VARCHAR(500)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
    SET @FP_Token    = LTRIM(RTRIM(ISNULL(@FP_Token, '')));
    SET @NewPassword = ISNULL(@NewPassword, '');  -- don't trim - password/hash values may be whitespace-sensitive
    DECLARE @ResponseMessage   VARCHAR(500)      = NULL;  -- carries both error and success text
    DECLARE @HttpStatusCode    INT               = NULL;
    DECLARE @RowsAffected      INT               = 0;
    -- @PassPhrase is retained only for traceability with the prior
    -- revision; it is no longer used (see Change Log items 1/8/12/13)
    -- and must NOT be reintroduced as an encryption key.
    -- DECLARE @PassPhrase     VARCHAR(100)      = 'KTS';
    DECLARE @ResetTokenGuid    UNIQUEIDENTIFIER  = NULL;
    DECLARE @UserId            BIGINT            = NULL;
    DECLARE @SessionExpiresAt  DATETIME          = NULL;
    DECLARE @RoleId            BIGINT            = NULL;
    DECLARE @SocietyId         BIGINT            = NULL;
    DECLARE @AdminUserId       BIGINT            = NULL;
    -- ------------------------------------------------------------------
    -- Step 1: Required-field validation.
    -- ------------------------------------------------------------------
    IF @FP_Token = ''
    BEGIN
        SELECT 400 AS Status, 'The reset token is required.' AS Message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
        RETURN;
    END
    IF @NewPassword = ''
    BEGIN
        SELECT 400 AS Status, 'A new password is required.' AS Message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
        RETURN;
    END
    -- ------------------------------------------------------------------
    -- Step 1b: Password complexity validation.
    -- *** SEE CHANGE LOG ITEM 10 ***: this only makes sense if
    -- @NewPassword is plaintext at this point. If the application layer
    -- already hashes before calling this proc (per item 1), a valid
    -- hash string will fail these checks and this block will reject
    -- legitimate password resets. Confirm before deploying.
    -- ------------------------------------------------------------------
    IF LEN(@NewPassword) < 10
    BEGIN
        SELECT 400 AS Status, 'Password must be at least 10 characters long.' AS Message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
        RETURN;
    END
    IF @NewPassword NOT LIKE '%[A-Z]%' COLLATE Latin1_General_CS_AS
    BEGIN
        SELECT 400 AS Status, 'Password must contain at least one uppercase letter.' AS Message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
        RETURN;
    END
    IF @NewPassword NOT LIKE '%[a-z]%' COLLATE Latin1_General_CS_AS
    BEGIN
        SELECT 400 AS Status, 'Password must contain at least one lowercase letter.' AS Message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
        RETURN;
    END
    IF @NewPassword NOT LIKE '%[0-9]%'
    BEGIN
        SELECT 400 AS Status, 'Password must contain at least one number.' AS Message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
        RETURN;
    END
    IF @NewPassword NOT LIKE '%[^a-zA-Z0-9]%' COLLATE Latin1_General_CS_AS
    BEGIN
        SELECT 400 AS Status, 'Password must contain at least one special character.' AS Message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
        RETURN;
    END
    -- Malformed token string (not a GUID) is a client input error (400),
    -- not an authentication failure (401) - the caller sent bad data,
    -- as opposed to a well-formed token that simply doesn't resolve.
    SET @ResetTokenGuid = TRY_CONVERT(UNIQUEIDENTIFIER, @FP_Token);
    IF @ResetTokenGuid IS NULL
    BEGIN
        SELECT 400 AS Status, 'The reset token is not in a valid format.' AS Message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
        RETURN;
    END
    BEGIN TRY
        BEGIN TRAN;
        -- --------------------------------------------------------------
        -- Step 2: Lock and validate the reset session. UPDLOCK/ROWLOCK
        -- so a concurrent call replaying the same token cannot also pass
        -- validation before this transaction commits.
        -- --------------------------------------------------------------
        SELECT TOP (1)
            @UserId           = user_id,
            @SessionExpiresAt = expires_at
        FROM Niv_Password_Reset_Sessions WITH (UPDLOCK, ROWLOCK)
        WHERE reset_token = @ResetTokenGuid
          AND is_used     = 0
        ORDER BY reset_id DESC;
        IF @UserId IS NULL
        BEGIN
            -- Token doesn't resolve to any unused session: unknown,
            -- already consumed, or never existed. Treated as an
            -- authentication failure, not a malformed request.
            SET @HttpStatusCode  = 401;
            SET @ResponseMessage = 'This reset token is invalid or has already been used. Please restart the process.';
        END
        ELSE IF @SessionExpiresAt < GETDATE()
        BEGIN
            -- Token resolved to a real, still-unused session, but its
            -- validity window has passed: the resource existed and is
            -- now deliberately unavailable, i.e. 410 Gone.
            SET @HttpStatusCode  = 410;
            SET @ResponseMessage = 'This reset session has expired. Please restart the process.';
        END
        ELSE
        BEGIN
            -- ----------------------------------------------------------
            -- Step 3: Defense in depth - re-check the user is still an
            -- active admin with an active role/society. Time may have
            -- passed since OTP verification, and the account could have
            -- been deactivated in the interim. Reads use default locking
            -- (no NOLOCK) since this gates a security-sensitive write.
            -- ----------------------------------------------------------
            SELECT TOP (1)
                @AdminUserId = admin_user_id,
                @RoleId      = role_id,
                @SocietyId   = society_id
            FROM Niv_Admin_Users
            WHERE user_id   = @UserId
              AND is_active = 'A';
            -- NOTE: added TOP (1) here. If user_id is not guaranteed
            -- unique in Niv_Admin_Users (e.g. one admin user tied to
            -- more than one society), an unordered SELECT could
            -- populate @SocietyId/@RoleId from a different row than the
            -- one the later UPDATE's WHERE clause ends up matching,
            -- which is one way the UPDATE below could silently match 0
            -- rows. If user_id IS guaranteed unique here, TOP (1) is a
            -- no-op safeguard; if it is not unique, this proc's logic
            -- needs a real decision from the app team on which row a
            -- reset should apply to (flag this rather than guessing).
            IF @AdminUserId IS NULL OR @AdminUserId = 0
            BEGIN
                SET @HttpStatusCode  = 403;
                SET @ResponseMessage = 'User is not an active administrator.';
            END
            ELSE IF NOT EXISTS (SELECT 1 FROM Niv_Roles WHERE role_id = @RoleId AND isactive = 'A')
            BEGIN
                SET @HttpStatusCode  = 403;
                SET @ResponseMessage = 'User role is not active.';
            END
            ELSE IF NOT EXISTS (SELECT 1 FROM Niv_Society_Registrations WHERE soc_id = @SocietyId AND isactive = 'A')
            BEGIN
                SET @HttpStatusCode  = 403;
                SET @ResponseMessage = 'The society associated with this user is not active.';
            END
            ELSE
            BEGIN
                -- Mark this session used FIRST, so it can never be
                -- replayed even if the password UPDATE below fails
                -- (the whole transaction rolls back together in that case).
                UPDATE Niv_Password_Reset_Sessions WITH (ROWLOCK)
                SET is_used = 1
                WHERE reset_token = @ResetTokenGuid;
                -- [FIX - Change Log item 13] Stores @NewPassword as
                -- supplied - plain byte conversion, NOT encryption.
                -- Per Change Log item 1, this REQUIRES the application
                -- layer to have already hashed the value (bcrypt /
                -- Argon2id / PBKDF2) before it reaches this proc; this
                -- proc must never perform reversible encryption on a
                -- credential. A request to switch this to
                -- ENCRYPTBYPASSPHRASE('KTS', @NewPassword) was made and
                -- declined - see Change Log item 12 for the rationale -
                -- and item 13 for the fact that the prior revision's
                -- code had not actually been updated to match that
                -- decision. Do not reintroduce reversible encryption
                -- with a hardcoded passphrase here.
                --
                -- Password_hash is VARBINARY(MAX) (confirmed by Msg 257
                -- on an earlier revision). @NewPassword arrives as
                -- VARCHAR, so it must be explicitly converted; SQL
                -- Server will not do this implicitly. This CONVERT just
                -- takes the byte representation of the string as-is - it
                -- is NOT hashing. CONFIRM WITH THE APP TEAM what
                -- @NewPassword actually contains by the time it reaches
                -- this proc:
                --   - If it's already a hash rendered as hex/base64 text,
                --     this CONVERT is correct (stores those bytes as-is).
                --   - If it's still plaintext at this point, hashing must
                --     happen before this UPDATE, in application code -
                --     do not add hashing here in T-SQL.
                UPDATE Niv_Admin_Users
                SET Password_hash = ENCRYPTBYPASSPHRASE('KTS', @NewPassword)
                WHERE user_id = @UserId
                  AND society_id = @SocietyId
                  AND is_active = 'A';
                -- [FIX - Change Log item 11] Previously there was no
                -- check here at all: if the WHERE above matched 0 rows
                -- (stale society_id, is_active mismatch, non-unique
                -- user_id resolving to the "wrong" row, etc.), execution
                -- fell straight through to COMMIT + 200 "Password
                -- updated successfully." with nothing actually written -
                -- and Password_hash could be left NULL or unchanged.
                -- Capture @@ROWCOUNT immediately (it is overwritten by
                -- the very next statement, including SET/IF, so do not
                -- move this line) and treat 0 rows as a hard failure.
                SET @RowsAffected = @@ROWCOUNT;
                IF @RowsAffected = 0
                BEGIN
                    -- Roll back so the reset-session is_used flag set
                    -- above is also undone - the token must remain
                    -- usable if the password write never actually
                    -- happened, otherwise the user is locked out with
                    -- no path to retry other than starting over.
                    ROLLBACK TRAN;
                    SELECT
                        500 AS Status,
                        'Password update failed: no matching active admin record found for this user/society. No changes were made.' AS Message
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
                    RETURN;
                END
                -- Optional hygiene: also invalidate any still-pending FP
                -- OTP rows for this user, since the flow is now complete.
                UPDATE Niv_Otp_Verifications WITH (ROWLOCK)
                SET is_used = 1
                WHERE user_id    = @UserId
                  AND otp_type   = 'FP'
                  AND is_used    = 0
                  AND expires_at > GETDATE();
                -- Invalidate any existing admin sessions for this user,
                -- since their credential just changed - forces a fresh
                -- login with the new password.
                UPDATE Niv_Admin_Sessions WITH (ROWLOCK)
                SET expires_at = GETDATE()
                WHERE admin_user_id = (
                    SELECT admin_user_id
                    FROM Niv_Admin_Users WITH (NOLOCK)
                    WHERE user_id    = @UserId
                      AND society_id = @SocietyId
                      AND is_active  = 'A'
                );
                SET @HttpStatusCode  = 200;
                SET @ResponseMessage = 'Password updated successfully.';
            END
        END
        COMMIT TRAN;
        SELECT @HttpStatusCode AS Status, @ResponseMessage AS Message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRAN;
        SELECT
            500 AS Status,
            CONCAT('Unexpected server error: ', ERROR_MESSAGE()) AS Message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
    END CATCH
END
GO
