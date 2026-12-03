/****** Object:  StoredProcedure [dbo].[USP_Admin_Logout]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================================================
-- Procedure    : dbo.USP_Admin_Logout
-- Author       : Venkatesh Battina
-- Created By   : Venkata Ramana
-- Created      : 2026-08-12
-- Modified     : 2026-08-12  -- bug fixes applied, see Notes below
-- Purpose      : Logs a user out by expiring their active session in
--                Niv_Admin_Sessions, based on a supplied session token.
-- Parameters   : @session_token - VARCHAR(MAX) - the raw session token
--                presented by the client (before encryption/hashing lookup).
-- Returns      : A single JSON object: { "Status": <int>, "Message": <string> }
-- -----------------------------------------------------------------------------
-- Bug fixes applied in this version:
--   1. Missing RETURN after empty-token check meant execution fell through
--      into the session lookup even on invalid input. Fixed with a guard
--      clause (IF @ErrorCode IS NULL) around Step 2.
--   2. Missing RETURN after expired/invalid-session check meant execution
--      fell through into the UPDATE/COMMIT block even when @admin_id was 0,
--      which then unconditionally set Status = 200 "success" -- silently
--      overwriting a real 401 error. Fixed with a guard clause around Step 3.
--   3. UPDATE result was never checked, so a race condition (session expiring
--      between lookup and update) could still report success on 0 rows
--      affected. Fixed by checking @@ROWCOUNT after the UPDATE.
--   4. Typo in success message ("logedout" -> "logged out").
--   5. Inconsistent parameter casing (@session_Token vs @session_token)
--      normalized throughout.
--   6. Added SET XACT_ABORT ON so any runtime error automatically rolls
--      back the transaction, rather than relying solely on manual
--      ROLLBACK inside the CATCH block.
-- -----------------------------------------------------------------------------
-- Security note: the hardcoded passphrase 'KTS' should ideally be moved to
-- a secured config table, symmetric key, or extended property rather than
-- a literal in code.
-- =============================================================================
CREATE PROCEDURE [dbo].[USP_Admin_Logout]
    @session_token VARCHAR(MAX)
AS
BEGIN
    -- Prevents extra "(N rows affected)" result sets from interfering with
    -- the JSON SELECT returned to the caller.
    SET NOCOUNT ON;
    -- Ensures that if any runtime error occurs inside the transaction,
    -- SQL Server automatically rolls it back rather than leaving it open.
    SET XACT_ABORT ON;
    -- -------------------------------------------------------------------
    -- Normalize input: trim whitespace and coalesce NULL to empty string
    -- so the empty-check below behaves consistently for NULL or blank input.
    -- -------------------------------------------------------------------
    SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
    -- -------------------------------------------------------------------
    -- Local working variables
    -- -------------------------------------------------------------------
    DECLARE @ErrorMsg   VARCHAR(500) = NULL;   -- Message returned to caller
    DECLARE @ErrorCode  INT          = NULL;   -- HTTP-style status code returned to caller
    DECLARE @PassPhrase VARCHAR(100) = 'KTS';  -- Passphrase used to decrypt stored session tokens
    DECLARE @admin_id   BIGINT       = 0;      -- Resolved admin_session_id for the matching session
    -- =====================================================================
    -- STEP 1: Reject empty/missing session tokens immediately.
    -- =====================================================================
    IF @session_token = ''
    BEGIN
        SET @ErrorCode = 401;
        SET @ErrorMsg  = 'Invalid session!';
    END
    -- =====================================================================
    -- STEP 2: Look up the session only if Step 1 did not already fail.
    -- Guard clause (IF @ErrorCode IS NULL) replaces the missing RETURN
    -- from the original code, so we don't waste a lookup on bad input
    -- and don't risk a later success overwriting this failure.
    -- =====================================================================
    IF @ErrorCode IS NULL
    BEGIN
        -- Decrypt each stored token and compare to the token supplied by
        -- the caller; only consider sessions that have not yet expired.
        SELECT @admin_id = admin_session_id
        FROM   Niv_Admin_Sessions WITH (NOLOCK)
        WHERE  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, session_token)) = @session_token
          AND  expires_at >= GETDATE();
        IF @admin_id IS NULL OR @admin_id = 0
        BEGIN
            SET @ErrorCode = 401;
            SET @ErrorMsg  = 'Session expired!';
        END
    END
    -- =====================================================================
    -- STEP 3: Expire the session only if Steps 1 and 2 both succeeded.
    -- =====================================================================
    IF @ErrorCode IS NULL
    BEGIN
        BEGIN TRY
            BEGIN TRANSACTION;
                -- Mark the session as expired "now" rather than deleting
                -- the row, preserving history/audit trail.
                UPDATE Niv_Admin_Sessions WITH (ROWLOCK)
                SET    expires_at = GETDATE()
                WHERE  admin_session_id = @admin_id;
                update NIV_FCM_Device_Token_Admin with (rowlock) set isactive = 'D' where adminid = @admin_id and isactive = 'A'
                -- Defensive check: confirm the UPDATE actually matched a row.
                -- (Guards against a race condition where the session expired
                -- between the SELECT in Step 2 and this UPDATE.)
                IF @@ROWCOUNT = 0
                BEGIN
                    ROLLBACK TRANSACTION;
                    SET @ErrorCode = 401;
                    SET @ErrorMsg  = 'Session expired!';
                END
                ELSE
                BEGIN
                    COMMIT TRANSACTION;
                    SET @ErrorCode = 200;
                    SET @ErrorMsg  = 'User logged out successfully!';
                END
        END TRY
        BEGIN CATCH
            -- Roll back only if a transaction is still open (it may already
            -- have been rolled back above, or SQL Server may auto-abort it
            -- depending on the error, e.g. a doomed transaction).
            IF @@TRANCOUNT > 0
                ROLLBACK TRANSACTION;
            SET @ErrorCode = 500;
            SET @ErrorMsg  = 'An error occurred while logging out: ' + ERROR_MESSAGE();
        END CATCH
    END
    -- =====================================================================
    -- STEP 4: Always return a single JSON result, regardless of which
    -- branch above set @ErrorCode/@ErrorMsg.
    -- =====================================================================
    SELECT (
        SELECT
            @ErrorCode AS Status,
            @ErrorMsg  AS Message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    ) AS Result;
END
GO
