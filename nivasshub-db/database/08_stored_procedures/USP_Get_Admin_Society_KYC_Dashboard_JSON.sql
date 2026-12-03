/****** Object:  StoredProcedure [dbo].[USP_Get_Admin_Society_KYC_Dashboard_JSON]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkatesh Battina
-- Created:      2026-08-31
-- Modified:     2026-08-31
-- Modified By:  Venkata Ramana
-- Description:  Validates the caller's admin session token and, if valid,
--               returns the consolidated Society KYC onboarding dashboard
--               (societies, KYC documents, and summary counts) as a single
--               JSON payload.
--
-- Parameters:
--   @session_token   VARCHAR(MAX)  - Encrypted admin session token supplied
--                                    by the caller. Required.
--
-- Returns:      Single-row, single-column JSON result set:
--               {
--                   "Status":  <int>,     -- HTTP-style status code
--                   "Message": <string>,  -- Human-readable status message
--                   "Data":    { ... }    -- Dashboard JSON payload (null on error)
--               }
--
-- Change Log:
-- -----------------------------------------------------------------------
-- Date         Author              Description
-- -----------  ------------------  ------------------------------------
-- 2026-08-31   Venkata Ramana      Initial version.
--                                  - Added TRY/CATCH with explicit
--                                    transaction handling (BEGIN TRAN /
--                                    COMMIT / ROLLBACK) around the
--                                    validation + fetch logic.
--                                  - Added HTTP-style status codes:
--                                    200 Success, 400 Bad Request,
--                                    401 Unauthorized, 404 Not Found,
--                                    500 Internal Server Error.
--                                  - Removed unused/dead variables
--                                    (@soc_id, @expires_at, @stat) that
--                                    were declared but never populated
--                                    or referenced.
--                                  - Simplified @ProfileJson assignment;
--                                    removed redundant SELECT-within-
--                                    SELECT wrapper around the scalar
--                                    function call.
--                                  - Added ISNULL guard so that if
--                                    fn_ValidateAdminSession returns no
--                                    row at all, the caller still gets a
--                                    deterministic 401 response instead
--                                    of a silent NULL/NULL result.
--                                  - Standardized indentation (4 spaces)
--                                    and corrected spelling in comments.
-- =============================================
CREATE PROCEDURE [dbo].[USP_Get_Admin_Society_KYC_Dashboard_JSON]
    @session_token VARCHAR(MAX)
AS
BEGIN
    -- Prevents extra result sets (e.g. row-count messages) from
    -- interfering with the final SELECT returned to the caller.
    SET NOCOUNT ON;
    -- Ensures that on a runtime error, SQL Server automatically rolls
    -- back any open transaction rather than leaving it in an
    -- indeterminate/open state.
    SET XACT_ABORT ON;
    -----------------------------------------------------------------
    -- Declarations
    -----------------------------------------------------------------
    DECLARE @ErrorMsg    VARCHAR(500) = NULL;   -- Response message. Also doubles as the
                                                 -- "has a prior step already failed?" flag:
                                                 -- every subsequent check is guarded with
                                                 -- "IF @ErrorCode IS NULL" so the first
                                                 -- failure wins and later checks are skipped.
    DECLARE @ErrorCode   INT          = NULL;   -- HTTP-style response status code.
    DECLARE @PassPhrase  VARCHAR(100) = 'KTS';  -- Passphrase used to decrypt the session
                                                 -- token via DECRYPTBYPASSPHRASE.
    DECLARE @CurrentDateTime DATETIME = GETDATE();  -- Computed ONCE here; GETDATE() cannot be
                                                     -- called inside fn_ValidateAdminSession's
                                                     -- body (non-deterministic functions are not
                                                     -- allowed in scalar UDFs), so the current
                                                     -- timestamp must be supplied by the caller.
    DECLARE @AdminId     BIGINT        = 0;       -- Resolved admin_user_id from the session.
    DECLARE @UserId      BIGINT        = NULL;    -- Resolved user_id (kept numeric end-to-end,
                                                    -- no unnecessary casting).
    DECLARE @RoleName    VARCHAR(50)   = NULL;    -- Resolved role name, reserved for future
                                                    -- role-based authorization checks / auditing.
    DECLARE @ProfileJson NVARCHAR(MAX) = NULL;    -- Dashboard JSON payload returned by
                                                    -- dbo.fn_Get_KYC_Dashboard_JSON().
    -- NOTE: @soc_id, @expires_at, and @stat from the original version were
    -- declared but never assigned or read anywhere in the procedure body.
    -- They have been removed as dead code. If token-level society/expiry/
    -- status details are needed later, re-introduce them only once they
    -- are actually populated from fn_ValidateAdminSession (or an
    -- equivalent lookup) and consumed downstream.
    BEGIN TRY
        -----------------------------------------------------------------
        -- Step 0: Input validation
        -----------------------------------------------------------------
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        IF @session_token = ''
        BEGIN
            SET @ErrorCode = 400;   -- 400 Bad Request
            SET @ErrorMsg  = 'Session token is required.';
        END
        -----------------------------------------------------------------
        -- Step 1: Validate admin session (only if Step 0 passed)
        -----------------------------------------------------------------
        IF @ErrorCode IS NULL
        BEGIN
            SELECT TOP (1)
                   @AdminId   = v.AdminUserId,
                   @UserId    = v.UserId,
                   @RoleName  = v.RoleName,
                   @ErrorCode = v.ErrorCode,
                   @ErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDateTime) AS v;
            -- BUG FIX: If the TVF returns zero rows (e.g. token not found
            -- at all), @ErrorCode/@ErrorMsg remain NULL from the outer
            -- DECLARE and the final response would incorrectly show
            -- "Status": null instead of a proper failure code. Default to
            -- 401 Unauthorized in that case.
            IF @ErrorCode IS NULL
            BEGIN
                SET @ErrorCode = 401;   -- 401 Unauthorized
                SET @ErrorMsg  = 'Invalid or expired session token.';
            END
        END
        -----------------------------------------------------------------
        -- Step 2: Fetch KYC dashboard data (only if session is valid)
        -----------------------------------------------------------------
        IF @ErrorCode = 200
        BEGIN
            BEGIN TRAN;
                -- BUG FIX: Original code wrapped the scalar function call
                -- in an unnecessary "SELECT @x = (SELECT fn(...))"
                -- sub-select. A scalar function returns a single scalar
                -- value, so it can be assigned directly.
                SELECT @ProfileJson = dbo.fn_Get_KYC_Dashboard_JSON();
                IF @ProfileJson IS NULL
                BEGIN
                    SET @ErrorCode = 404;   -- 404 Not Found
                    SET @ErrorMsg  = 'Details not found.';
                END
                ELSE
                BEGIN
                    SET @ErrorCode = 200;   -- 200 OK
                    SET @ErrorMsg  = 'Details fetched successfully.';
                END
            COMMIT TRAN;
        END
        -----------------------------------------------------------------
        -- Step 3: Build and return the standard JSON response envelope
        -----------------------------------------------------------------
        SELECT (
            SELECT
                @ErrorCode               AS Status,
                @ErrorMsg                AS Message,
                JSON_QUERY(@ProfileJson) AS Data
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        ) AS Result;
    END TRY
    BEGIN CATCH
        -----------------------------------------------------------------
        -- Roll back only if a transaction is still open at the point
        -- of failure (e.g. the error occurred inside the Step 2 TRAN).
        -----------------------------------------------------------------
        IF @@TRANCOUNT > 0
            ROLLBACK TRAN;
        DECLARE @CatchErrorMsg NVARCHAR(500) = ERROR_MESSAGE();
        -----------------------------------------------------------------
        -- 500 Internal Server Error - unexpected runtime failure
        -----------------------------------------------------------------
        SELECT (
            SELECT
                500                AS Status,
                @CatchErrorMsg     AS Message,
                CAST(NULL AS NVARCHAR(MAX)) AS Data
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        ) AS Result;
    END CATCH
END;
GO
