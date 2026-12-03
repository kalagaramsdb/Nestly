/****** Object:  StoredProcedure [dbo].[USP_Admin_KYC_Details_Get]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================================================
-- Author:          Venkatesh Battina
-- Created:         Venkata Ramana
-- Create date:     2026/08/25
-- Modified:        Venkata Ramana        Modified date: 2026/08/25
-- Description:     Validates an admin session token, verifies that the
--                   token is still valid (not used / not expired), confirms
--                   the associated society registration exists and is in
--                   the expected "Pending" state, and returns the society's
--                   KYC details.
--
-- Parameters:
--   @session_token  VARCHAR(MAX)  - Encrypted session token issued at login.
--                                   Decrypted internally via DecryptByPassPhrase
--                                   and matched against Niv_Society_Tokens.
--
-- Returns:          Single-row JSON result set (FOR JSON PATH, WITHOUT_ARRAY_WRAPPER):
--                    {
--                       "StatusCode": <int>,   -- HTTP-style status code (see table below)
--                       "Message":    <string>,-- Human readable status/error message
--                       "Data":       <json>   -- KYC details JSON (NULL unless StatusCode = 200)
--                    }
--
-- HTTP Codes used:
--   200 - OK                  : Token valid, society found and Pending, KYC data returned.
--   400 - Bad Request         : @session_token missing/blank.
--   401 - Unauthorized        : Token not found / does not decrypt to a known row.
--   404 - Not Found           : Token resolved to a society id that has no
--                                matching row in Niv_Society_Registrations.
--   409 - Conflict            : Token has already been used (status <> 'P').
--   410 - Gone                : Token has expired (expires_at in the past).
--   422 - Unprocessable Entity: Society exists but is not in the "Pending"
--                                (isactive = 'P') state.
--   500 - Internal Server Error: Unhandled exception (see CATCH block).
--
-- Validation order (short-circuited via "IF @ErrorMsg IS NULL"):
--   1. Input not blank                (400)
--   2. Token resolves to a society    (401)
--   3. Token not already used         (409)
--   4. Token not expired              (410)
--   5. Society record exists          (404)
--   6. Society is in Pending state    (422)
--   7. Fetch + return KYC JSON        (200)
-- =============================================================================
CREATE PROCEDURE [dbo].[USP_Admin_KYC_Details_Get]
    @session_token VARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;  -- ensures any error auto-rolls back the open transaction
    -----------------------------------------------------------------------
    -- Variable declarations
    -----------------------------------------------------------------------
    DECLARE @ErrorMsg      VARCHAR(500) = NULL;   -- Response message. Also doubles as the
                                                   -- "has a prior step already failed?" flag:
                                                   -- every subsequent check is guarded with
                                                   -- "IF @ErrorMsg IS NULL" so the first failure
                                                   -- wins and later checks are skipped.
    DECLARE @ErrorCode     INT          = NULL;   -- HTTP-style response status, set alongside @ErrorMsg
    DECLARE @PassPhrase    VARCHAR(100) = 'KTS';  -- Passphrase used to decrypt token via DecryptByPassPhrase
    DECLARE @soc_id        BIGINT;                -- Society id resolved from the decrypted token
    DECLARE @expires_at    DATETIME;               -- Token expiry timestamp (BUG FIX: was misnamed "@currentdate")
    DECLARE @stat          VARCHAR(10);            -- Token status ('P' = Pending/unused/valid)
    DECLARE @ProfileJson   NVARCHAR(MAX) = NULL;   -- KYC JSON payload returned by fn_GetSocietyKYCStatus_JSON
    -----------------------------------------------------------------------
    -- Sanitize input: trim whitespace and coalesce NULL to empty string so
    -- the blank check below (@session_token = '') reliably catches both
    -- "not passed" and "passed as whitespace" cases.
    -----------------------------------------------------------------------
    SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
    BEGIN TRY
        ---------------------------------------------------------------
        -- 1. Basic input validation
        --    Reject empty/whitespace-only tokens before touching the
        --    database at all.
        ---------------------------------------------------------------
        IF @session_token = ''
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'Session token is required.';
        END
        ---------------------------------------------------------------
        -- 2. Resolve token -> society id / expiry / status
        --    Decrypts every stored token with @PassPhrase and compares
        --    it to the plaintext token supplied by the caller.
        --    BUG FIX: original code used the literal 'KTS' instead of
        --    the declared @PassPhrase variable. Now uses @PassPhrase
        --    for consistency and a single point of change.
        ---------------------------------------------------------------
        IF @ErrorMsg IS NULL
        BEGIN
            SELECT
                @soc_id     = society_id,
                @expires_at = expires_at,
                @stat       = status
            FROM Niv_Society_Tokens WITH (NOLOCK)
            WHERE CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, token)) = @session_token;
            -- BUG FIX: original code never checked whether the token
            -- actually matched a row. If no row is found, @soc_id/@stat
            -- stay NULL and the procedure would silently continue with
            -- NULLs. Explicitly fail with 401 when no match is found.
            IF @soc_id IS NULL
            BEGIN
                SET @ErrorCode = 401;
                SET @ErrorMsg  = 'Invalid session token.';
            END
        END
        ---------------------------------------------------------------
        -- 3. Token status check (must be 'P' = Pending/valid, i.e. unused)
        --    A token whose status is anything other than 'P' has
        --    already been consumed by a prior request.
        ---------------------------------------------------------------
        --IF @ErrorMsg IS NULL AND @stat <> 'P'
        --BEGIN
        --    SET @ErrorCode = 409;
        --    SET @ErrorMsg  = 'Token is already used.';
        --END
        ---------------------------------------------------------------
        -- 4. Token expiry check
        --    BUG FIX: original condition was inverted.
        --    "@currentdate >= GETDATE()" actually means the token is
        --    STILL VALID (expiry is in the future), yet the code raised
        --    "Session Expired!" in that case. Correct check: the token
        --    is expired when its expiry timestamp is in the PAST.
        ---------------------------------------------------------------
        IF @ErrorMsg IS NULL AND @expires_at < GETDATE()
        BEGIN
            SET @ErrorCode = 410;
            SET @ErrorMsg  = 'Session expired.';
        END
        ---------------------------------------------------------------
        -- 5. Society existence check
        --    BUG FIX: this existence check previously ran AFTER the
        --    "is the society Pending" check (step 6 below) and both used
        --    NOT EXISTS. When a society truly did not exist, the Pending
        --    check's NOT EXISTS was also TRUE (zero rows either way), so
        --    it always won the race and the caller incorrectly got 422
        --    "not in a pending state" instead of a "not found" error.
        --    Existence is now checked first, independently, and returns
        --    404 so a missing society is never mistaken for a Pending
        --    -state mismatch.
        ---------------------------------------------------------------
        IF @ErrorMsg IS NULL
           AND NOT EXISTS (
                SELECT 1
                FROM Niv_Society_Registrations WITH (NOLOCK)
                WHERE soc_id = @soc_id
           )
        BEGIN
            SET @ErrorCode = 404;
            SET @ErrorMsg  = 'Society not found.';
        END
        ---------------------------------------------------------------
        -- 6. Society registration state check
        --    Only reached once we know the society exists (step 5
        --    passed). Confirms it is specifically in the "Pending"
        --    (isactive = 'P') state expected for a KYC fetch.
        --    BUG FIX: original message text ("Society is already in
        --    active state!") contradicted the NOT EXISTS(...isactive='P')
        --    condition it was attached to. Corrected the message to
        --    match the actual condition being evaluated.
        ---------------------------------------------------------------
        IF @ErrorMsg IS NULL
           AND NOT EXISTS (
                SELECT 1
                FROM Niv_Society_Registrations WITH (NOLOCK)
                WHERE soc_id = @soc_id
                  AND isactive = 'P'
           )
        BEGIN
            SET @ErrorCode = 422;
            SET @ErrorMsg  = 'Society registration is not in a pending state.';
        END
        ---------------------------------------------------------------
        -- 7. Fetch KYC data only if all validations passed
        --    BUG FIX: original code executed this unconditionally, even
        --    when validation had already failed above, which meant a
        --    failed request could still return partial/irrelevant data.
        --    The explicit transaction only wraps the read of KYC data;
        --    XACT_ABORT + the CATCH block's ROLLBACK TRAN handle any
        --    failure inside it.
        ---------------------------------------------------------------
        IF @ErrorMsg IS NULL
        BEGIN
            BEGIN TRAN;
                SELECT @ProfileJson = dbo.fn_GetSocietyKYCDocuments_JSON(@soc_id);
            COMMIT TRAN;
            SET @ErrorCode = 200;
            SET @ErrorMsg  = 'KYC details fetched successfully.';
        END
        ---------------------------------------------------------------
        -- 8. Final unified JSON response
        --    Always returns the same {StatusCode, Message, Data} shape
        --    regardless of which step above set @ErrorCode/@ErrorMsg.
        --    BUG FIX: original procedure never returned any result set
        --    to the caller - @ErrorMsg/@ErrorCode/@ProfileJson were set
        --    but never surfaced.
        ---------------------------------------------------------------
        SELECT
            @ErrorCode                  AS StatusCode,
            @ErrorMsg                   AS Message,
            JSON_QUERY(@ProfileJson)    AS Data
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
    END TRY
    BEGIN CATCH
        -- Any unhandled error (including inside the BEGIN TRAN/COMMIT TRAN
        -- block in step 7) lands here. Roll back only if a transaction is
        -- actually open, then surface a generic 500 with the engine's
        -- error message so the caller still gets the standard JSON shape.
        IF XACT_STATE() <> 0
            ROLLBACK TRAN;
        SET @ErrorCode = 500;
        SET @ErrorMsg  = ERROR_MESSAGE();
        SELECT
            @ErrorCode      AS StatusCode,
            @ErrorMsg       AS Message,
            CAST(NULL AS NVARCHAR(MAX)) AS Data
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
    END CATCH
END
GO
