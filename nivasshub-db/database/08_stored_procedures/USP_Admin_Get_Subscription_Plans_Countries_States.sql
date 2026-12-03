/****** Object:  StoredProcedure [dbo].[USP_Admin_Get_Subscription_Plans_Countries_States]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================================================
-- Author:      Himasaiteja Tummala
-- Modified by: Venkata Ramana
-- Create date: 17/08/2026
--
-- Revision history:
--   1) Original SA-only authorization check compared against @RoleId, which
--      was never populated, so it was always evaluated against role_id = 0.
--      Role resolution was moved into one consolidated lookup
--      (admin_user_id -> user_id, role_id, role name) instead of multiple
--      redundant round trips.
--   2) Removed a dead/unrelated code block referencing an undeclared
--      @umail parameter and querying Niv_Users — that belonged to a
--      customer login flow, not this admin session flow, and did not
--      compile as originally written.
--   3) Output changed from a tabular StatusCode/Message/Result result set
--      to a single JSON object via FOR JSON PATH, matching the API
--      response contract.
--   4) JSON_QUERY(@plansJson) was previously wrapped inside a CASE
--      expression in the final SELECT. FOR JSON PATH only recognizes
--      JSON_QUERY(...) as "nested JSON" when it is the bare, top-level
--      expression for that column — wrapping it in CASE hid that pattern
--      and caused Result to be JSON-escaped as a plain string instead of
--      embedded as nested JSON. Fixed by pre-computing @ResultJson in a
--      separate step before the final SELECT.
--   5) THIS REVISION — session/role resolution extracted into
--      dbo.fn_ValidateAdminSession() and reused here via CROSS APPLY,
--      instead of duplicating that query inline in every admin SP. Doing
--      this surfaced and fixed a bug that only shows up once the logic
--      lives inside a function: SQL Server does not allow calling
--      GETDATE() from within a function body ("side-effecting operator"
--      error). @CurrentDateTime is now computed once here, by the caller,
--      and passed into the function explicitly. This also removes a
--      subtle race: previously the "is the token still valid" check and
--      the rest of the procedure's logic could straddle a clock tick;
--      now every check in this call uses one consistent @CurrentDateTime.
--
-- Description: Validates an admin session token via
--              dbo.fn_ValidateAdminSession(), confirms the associated
--              admin account is active and holds the 'SA' (Super Admin)
--              role, and returns the active subscription plans JSON
--              payload produced by fn_GetActiveSubscriptionPlansJson(),
--              wrapped in a single JSON response object.
--
-- HTTP Codes used:
--   200 OK             - plans retrieved successfully
--   400 Bad Request     - session token missing/empty
--   401 Unauthorized     - session token invalid or expired
--   403 Forbidden         - admin account inactive, or caller is not an
--                          SA (Super Admin) user
--   404 Not Found         - admin account not found, or no active
--                          subscription plans found
--
-- Usage:       EXEC dbo.USP_Admin_Get_Subscription_Plans_Countries_States
--                  @session_token = '<token>';
--
-- Sample success response:
--   { "StatusCode": 200, "Message": "Subscription plans retrieved successfully.", "Result": [ {...} ] }
--
-- Sample failure response:
--   { "StatusCode": 400, "Message": "Session token is required.", "Result": null }
-- =============================================================================
CREATE PROCEDURE [dbo].[USP_Admin_Get_Subscription_Plans_Countries_States]
    @session_token VARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    ------------------------------------------------------------------
    -- Declarations
    ------------------------------------------------------------------
    DECLARE @ErrorMsg          VARCHAR(200)  = NULL;  -- matches fn_ValidateAdminSession.ErrorMsg width
    DECLARE @ErrorCode         INT           = NULL;
    DECLARE @PassPhrase        VARCHAR(100)  = 'KTS'; -- NOTE: consider moving to a secured key store
    DECLARE @CurrentDateTime   DATETIME      = GETDATE(); -- computed ONCE here; GETDATE() is illegal
                                                            -- inside fn_ValidateAdminSession's body, so
                                                            -- it must be supplied by the caller.
    DECLARE @AdminUserId BIGINT       = 0;
    DECLARE @UserId      BIGINT       = 0;
    DECLARE @RoleId      BIGINT       = 0;
    DECLARE @RoleName    VARCHAR(50)  = NULL;
    DECLARE @plansJson   NVARCHAR(MAX) = NULL;
    DECLARE @ResultJson  NVARCHAR(MAX) = NULL;
    ------------------------------------------------------------------
    -- Step 0: Basic input validation (caller-shape validation — this
    -- stays here rather than in the function, since "was a token even
    -- supplied" is an HTTP-layer concern, not a session-validity concern).
    ------------------------------------------------------------------
    SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
    IF @session_token = ''
    BEGIN
        SET @ErrorCode = 400;  -- Bad Request
        SET @ErrorMsg  = 'Session token is required.';
    END
    ------------------------------------------------------------------
    -- Step 1 & 2: Resolve + validate session and admin/role in one call
    -- to the shared function (single source of truth — no duplicated
    -- session/role query living in this procedure anymore).
    ------------------------------------------------------------------
    IF @ErrorCode IS NULL
    BEGIN
        SELECT TOP (1)
               @AdminUserId = v.AdminUserId,
               @UserId      = v.UserId,
               @RoleId      = v.RoleId,
               @RoleName    = v.RoleName,
               @ErrorCode   = v.ErrorCode,
               @ErrorMsg    = v.ErrorMsg
        FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDateTime) AS v;
    END
    ------------------------------------------------------------------
    -- Step 3: Authorize. Only Super Admin (SA) users may call this
    -- procedure. fn_ValidateAdminSession() only vouches for "this is a
    -- real, active admin" (200); the SA-only rule is specific to THIS
    -- procedure, so it is decided here rather than inside the shared
    -- function.
    ------------------------------------------------------------------
    IF @ErrorCode = 200
    BEGIN
        IF @RoleName IS NULL OR @RoleName <> 'SA'
        BEGIN
            SET @ErrorCode = 403;  -- Forbidden
            SET @ErrorMsg  = 'Only SA (Super Admin) users are authorized to perform this action.';
        END
    END
    ------------------------------------------------------------------
    -- Step 4: Fetch the active subscription plans payload.
    -- TODO: this procedure is named "..._Plans_Countries_States" but
    -- only ever returns plan data. If countries/states data is
    -- required, add equivalent fn_GetActiveCountriesJson() /
    -- fn_GetActiveStatesJson() calls here and merge into the JSON
    -- response below. Left as-is since no such source function exists
    -- in the current schema.
    ------------------------------------------------------------------
    IF @ErrorCode = 200
    BEGIN
        SET @plansJson = dbo.fn_GetActiveSubscriptionPlansJson();
        IF @plansJson IS NULL
        BEGIN
            SET @ErrorCode = 404;  -- Not Found
            SET @ErrorMsg  = 'No active subscription plans were found.';
        END
        ELSE
        BEGIN
            SET @ErrorCode = 200;  -- OK
            SET @ErrorMsg  = 'Subscription plans retrieved successfully.';
        END
    END
    ------------------------------------------------------------------
    -- Step 5: Decide what goes into Result. Kept as a plain variable
    -- assignment BEFORE the final SELECT — see fix #4 in the header:
    -- JSON_QUERY() must appear bare/unwrapped in the SELECT list for
    -- FOR JSON PATH to treat it as nested JSON.
    ------------------------------------------------------------------
    SET @ResultJson = CASE WHEN @ErrorCode = 200 THEN @plansJson ELSE NULL END;
    ------------------------------------------------------------------
    -- Final response: single JSON object. JSON_QUERY(@ResultJson) must
    -- stay bare/unwrapped for its column so FOR JSON PATH embeds it as
    -- nested JSON rather than an escaped string. WITHOUT_ARRAY_WRAPPER
    -- collapses the single-row FOR JSON output into one flat object.
    ------------------------------------------------------------------
    SELECT
        @ErrorCode               AS StatusCode,
        @ErrorMsg                 AS Message,
        JSON_QUERY(@ResultJson)   AS Result
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
END
GO
