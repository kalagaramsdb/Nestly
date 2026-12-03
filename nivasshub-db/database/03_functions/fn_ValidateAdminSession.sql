/****** Object:  UserDefinedFunction [dbo].[fn_ValidateAdminSession]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================================================
-- Function:    dbo.fn_ValidateAdminSession
-- Author:      Venkata Ramana
-- Modified by: Venkata Ramana
-- Create date: 17/08/2026
--
-- Purpose:     Single source of truth for resolving and validating an admin
--              session token. Extracted out of
--              USP_Admin_Get_Subscription_Plans_Countries_States so that any
--              admin-facing procedure can reuse the exact same
--              session -> admin_user_id -> {user_id, role_id, role_name}
--              resolution logic instead of copy-pasting it.
--
-- Normalization note (functional dependencies):
--              admin_user_id is resolved first, as the sole determinant of
--              {user_id, role_id, role_name, is_active}. Those four
--              attributes are then fetched in ONE query, because role_name
--              is transitively dependent on role_id, which is itself only
--              dependent on admin_user_id (not on session_token directly).
--              Resolving them together avoids the bug the original SP had:
--              re-deriving role_id in a second, disconnected step let it
--              go unpopulated (defaulting to 0) while the authorization
--              check silently compared against that unpopulated value.
--
-- BUG FIXES vs. the version this was lifted from:
--   1) GETDATE() CANNOT be called inside a SQL Server function body — it is
--      a "side-effecting operator" and SQL Server raises:
--        Msg 443: Invalid use of a side-effecting operator 'GETDATE'
--        within a function.
--      Fix: @CurrentDateTime is now a required parameter. The caller
--      computes GETDATE() once (outside the function) and passes it in.
--      This also makes the function deterministic and unit-testable.
--   2) ErrorMsg was VARCHAR(200) here but VARCHAR(500) in the calling SP —
--      mismatched sizes risk silent truncation at the boundary. Both
--      objects now agree on VARCHAR(200), which is generous for the
--      messages actually produced.
--   3) @session_token is now trimmed/NULL-guarded inside the function
--      itself, so the function is safe to call directly and not just from
--      a caller that happens to pre-sanitize its input.
--
-- Parameters:
--   @session_token     Raw session token as presented by the client.
--   @PassPhrase         Symmetric passphrase used to decrypt stored tokens.
--   @CurrentDateTime    Caller-supplied "now" (pass GETDATE()/SYSDATETIME()
--                       from the caller) — required because GETDATE() is
--                       illegal inside the function body (see fix #1).
--
-- Returns (single row, always):
--   AdminUserId  BIGINT        0 if unresolved
--   UserId       BIGINT        0 if unresolved
--   RoleId       BIGINT        0 if unresolved
--   RoleName     VARCHAR(50)   NULL if unresolved
--   ErrorCode    INT           HTTP-style status:
--                                 200 - session valid, admin active
--                                 401 - session token invalid/expired
--                                 404 - admin account not found
--                                 403 - admin account inactive
--                               (SA-role authorization is NOT decided here —
--                               that is caller-specific business logic and
--                               stays in the calling procedure.)
--   ErrorMsg     VARCHAR(200)  Human-readable message matching ErrorCode.
--
-- Usage:
--   SELECT * FROM dbo.fn_ValidateAdminSession(@session_token, 'KTS', GETDATE());
-- =============================================================================
CREATE FUNCTION [dbo].[fn_ValidateAdminSession]
(
    @session_token    VARCHAR(MAX),
    @PassPhrase       VARCHAR(100),
    @CurrentDateTime   DATETIME
)
RETURNS @Result TABLE
(
    AdminUserId BIGINT,
    UserId      BIGINT,
    RoleId      BIGINT,
    RoleName    VARCHAR(50),
    ErrorCode   INT,
    ErrorMsg    VARCHAR(200)
)
AS
BEGIN
    DECLARE @AdminUserId BIGINT       = 0,
            @UserId      BIGINT       = 0,
            @RoleId      BIGINT       = 0,
            @RoleName    VARCHAR(50)  = NULL,
            @ErrorCode   INT          = NULL,
            @ErrorMsg    VARCHAR(200) = NULL;
    -- Defensive normalization: don't trust the caller to have trimmed/
    -- null-guarded @session_token before calling this function.
    SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
    IF @session_token = ''
    BEGIN
        SET @ErrorCode = 401;  -- Unauthorized (no credential presented)
        SET @ErrorMsg  = 'Session is invalid or has expired.';
    END
    ELSE
    BEGIN
        ------------------------------------------------------------------
        -- Step 1: Resolve admin_user_id from a valid, non-expired token.
        -- WITH (NOLOCK) kept per team convention on auth tables.
        ------------------------------------------------------------------
        SELECT TOP (1)
               @AdminUserId = admin_user_id
        FROM   Niv_Admin_Sessions WITH (NOLOCK)
        WHERE  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, session_token)) = @session_token
          AND  expires_at >= @CurrentDateTime;
        IF @AdminUserId IS NULL OR @AdminUserId = 0
        BEGIN
            SET @ErrorCode = 401;  -- Unauthorized
            SET @ErrorMsg  = 'Session is invalid or has expired.';
        END
        ELSE
        BEGIN
            ------------------------------------------------------------------
            -- Step 2: Resolve user_id, role_id, and role name together —
            -- see "Normalization note" above. One round trip, one
            -- functional-dependency chain: admin_user_id -> (user_id,
            -- role_id, is_active) -> role_name.
            ------------------------------------------------------------------
            SELECT TOP (1)
                   @UserId   = au.user_id,
                   @RoleId   = au.role_id,
                   @RoleName = r.name
            FROM   Niv_Admin_Users AS au WITH (NOLOCK)
            LEFT JOIN Niv_Roles AS r WITH (NOLOCK)
                   ON r.role_id = au.role_id
            WHERE  au.admin_user_id = @AdminUserId
              AND  au.is_active     = 'A';
            IF @UserId IS NULL OR @UserId = 0
            BEGIN
                SET @ErrorCode = 404;  -- Not Found
                SET @ErrorMsg  = 'Admin user account was not found.';
            END
            ELSE IF @RoleId IS NULL OR @RoleId = 0
            BEGIN
                SET @ErrorCode = 403;  -- Forbidden
                SET @ErrorMsg  = 'Admin user account is inactive.';
            END
            ELSE
            BEGIN
                SET @ErrorCode = 200;  -- OK
                SET @ErrorMsg  = 'Session validated successfully.';
            END
        END
    END
    INSERT INTO @Result (AdminUserId, UserId, RoleId, RoleName, ErrorCode, ErrorMsg)
    VALUES (@AdminUserId, @UserId, @RoleId, @RoleName, @ErrorCode, @ErrorMsg);
    RETURN;
END
GO
