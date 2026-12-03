/****** Object:  StoredProcedure [dbo].[USP_Admin_Get_Guard_Duty]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  2026-11-01
-- Modified by:  Venkata Ramana
-- Modified on:  2026-11-01
-- Description:  Returns the guard duty roster of the society that the
--               logged-in admin belongs to. The caller is identified only
--               by the session token. The procedure:
--                 1. validates the session token,
--                 2. checks that the admin's role holds one of the
--                    "Register Guard" permissions (85, 86, 87, 88),
--                 3. resolves the admin's society,
--                 4. reads the roster through
--                    dbo.fn_Get_Guard_Duty_Roster_JSON,
--                 5. writes an audit row to Niv_Admin_Audit_Logs.
--               Any unexpected failure is logged to Niv_Error_Log and a
--               generic 500 response with a trace id is returned.
--
-- Parameters:
--     @session_token  VARCHAR(MAX)  Admin session token. Required.
--     @ip_address     VARCHAR(45)   Caller IP address, for the audit log.
--                                   Optional (default NULL).
--     @user_agent     VARCHAR(MAX)  Caller user agent, for the audit log.
--                                   Optional (default NULL).
--
-- Returns:      One row, one column ("response") holding a JSON envelope:
--     {
--         "success"    : true | false,
--         "statusCode" : 200 | 400 | 401 | 403 | 500,
--         "errorCode"  : null | "SESSION_TOKEN_REQUIRED" | "SESSION_INVALID"
--                             | "SESSION_VALIDATION_FAILED" | "FORBIDDEN"
--                             | "ADMIN_INACTIVE" | "INTERNAL_SERVER_ERROR",
--         "message"    : "Human readable message",
--         "data"       : [ roster rows as returned by
--                          fn_Get_Guard_Duty_Roster_JSON ],
--         "meta"       : { "societyId": bigint, "totalRecords": int,
--                          "traceId": guid,
--                          "timestamp": "yyyy-MM-ddTHH:mm:ssZ" (UTC) }
--     }
--
-- HTTP status codes used:
--     200 OK                     Roster returned (an empty list is still 200).
--     400 Bad Request            Session token missing.
--     401 Unauthorized           Session token invalid or expired.
--     403 Forbidden              Missing permission, or admin inactive.
--     500 Internal Server Error  Unexpected failure (logged, see traceId).
--
-- Usage:        EXEC dbo.USP_Admin_Get_Guard_Duty
--                   @session_token = 'token-value',
--                   @ip_address    = '10.0.0.5',
--                   @user_agent    = 'Mozilla/5.0';
--
-- Dependencies: dbo.fn_ValidateAdminSession
--               dbo.fn_Get_Guard_Duty_Roster_JSON
--               dbo.Niv_Role_Permissions
--               dbo.Niv_Admin_Users
--               dbo.Niv_Admin_Audit_Logs   (written on 200)
--               dbo.Niv_Error_Log          (written on 500)
--
-- Change log:
-- ---------------------------------------------------------------------
-- Date        | Author          | Description
-- ---------------------------------------------------------------------
-- 2026-11-01  | Venkata Ramana  | Initial version: session validation,
--             |                 | permission check, society lookup and
--             |                 | roster read.
-- 2026-11-01  | Venkata Ramana  | Rewritten: removed the unfinished
--             |                 | template SELECT (syntax error) and
--             |                 | returns a JSON envelope; standard HTTP
--             |                 | codes; TRY/CATCH with transaction;
--             |                 | audit log on success; error log on
--             |                 | failure; roster no longer double
--             |                 | wrapped; null society handled;
--             |                 | NOLOCK removed from the authorization
--             |                 | read; unused variables removed;
--             |                 | spelling corrected.
-- ---------------------------------------------------------------------
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Admin_Get_Guard_Duty]
(
    @session_token VARCHAR(MAX),
    @ip_address    VARCHAR(45)  = NULL,
    @user_agent    VARCHAR(MAX) = NULL
)
AS
BEGIN
    -- Suppress "rows affected" messages so only the response is returned.
    SET NOCOUNT ON;
    -- Any run-time error doom the transaction and jumps to CATCH, so a
    -- half-written audit row can never be committed.
    SET XACT_ABORT ON;
    -- -----------------------------------------------------------------
    -- Response variables
    -- -----------------------------------------------------------------
    DECLARE @StatusCode   INT              = 200;                -- HTTP status code
    DECLARE @ErrorCode    VARCHAR(50)      = NULL;               -- Machine readable error code
    DECLARE @Message      NVARCHAR(500)    = N'Success';         -- Human readable message
    DECLARE @TraceId      UNIQUEIDENTIFIER = NEWID();            -- Support reference for this call
    DECLARE @DataJson     NVARCHAR(MAX)    = NULL;               -- Roster rows (JSON array)
    DECLARE @TotalRecords INT              = 0;                  -- Number of roster rows
    DECLARE @ResponseJson NVARCHAR(MAX)    = NULL;               -- Final JSON envelope
    -- -----------------------------------------------------------------
    -- Configuration
    -- -----------------------------------------------------------------
    DECLARE @PassPhrase   VARCHAR(100)     = 'KTS';              -- TODO: move to secure storage (never hardcode)
    DECLARE @CurrentDate  DATETIME         = GETDATE();          -- Computed once; GETDATE() is not allowed
                                                                 -- inside fn_ValidateAdminSession
    DECLARE @TimestampUtc VARCHAR(20)      =
            CONVERT(VARCHAR(19), SYSUTCDATETIME(), 126) + 'Z';   -- ISO 8601 UTC
    -- -----------------------------------------------------------------
    -- Session and authorization variables
    -- -----------------------------------------------------------------
    DECLARE @AdminId      BIGINT           = NULL;               -- Admin who owns the session
    DECLARE @RoleId       BIGINT           = NULL;               -- Role of the session owner
    DECLARE @SocietyId    BIGINT           = NULL;               -- Society the admin belongs to
    DECLARE @FnErrorCode  INT              = NULL;               -- Status returned by the session function
    DECLARE @FnErrorMsg   VARCHAR(500)     = NULL;               -- Message returned by the session function
    -- -----------------------------------------------------------------
    -- Helper variables
    -- -----------------------------------------------------------------
    DECLARE @RosterJson   NVARCHAR(MAX)    = NULL;               -- Full envelope from the roster function
    DECLARE @AuditJson    NVARCHAR(MAX)    = NULL;               -- Summary stored in the audit log
    DECLARE @ErrorLogged  BIT              = 0;                  -- 1 when the error log insert succeeded
    BEGIN TRY
        -- =============================================================
        -- Step 1: Validate input
        -- =============================================================
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'SESSION_TOKEN_REQUIRED';
            SET @Message    = N'Session token is required.';
        END;
        -- =============================================================
        -- Step 2: Authentication (validate the session token)
        -- =============================================================
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @AdminId     = v.AdminUserId,
                   @RoleId      = v.RoleId,
                   @FnErrorCode = v.ErrorCode,
                   @FnErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDate) AS v;
            IF @FnErrorCode IS NULL
            BEGIN
                -- The function returned nothing: treat as an invalid session.
                SET @StatusCode = 401;
                SET @ErrorCode  = 'SESSION_INVALID';
                SET @Message    = N'Invalid or expired session.';
            END
            ELSE IF @FnErrorCode <> 200
            BEGIN
                -- Pass the function's verdict through, but only if it is a
                -- valid HTTP error code. Anything else becomes 401.
                SET @StatusCode = CASE WHEN @FnErrorCode BETWEEN 400 AND 599
                                       THEN @FnErrorCode
                                       ELSE 401
                                  END;
                SET @ErrorCode  = 'SESSION_VALIDATION_FAILED';
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
            END
            ELSE IF @AdminId IS NULL OR @RoleId IS NULL
            BEGIN
                -- Function said 200 but gave no identity: never trust it.
                SET @StatusCode = 401;
                SET @ErrorCode  = 'SESSION_INVALID';
                SET @Message    = N'Invalid or expired session.';
            END;
        END;
        -- =============================================================
        -- Step 3: Authorization
        -- The role must hold ANY ONE of the permissions that allow
        -- viewing the Register Guard screen: 85, 86, 87, 88.
        -- No NOLOCK: authorization must read committed data.
        -- =============================================================
        IF @StatusCode = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Role_Permissions AS rp
                           WHERE  rp.role_id       = @RoleId
                             AND  rp.permission_id IN (85, 86, 87, 88))
        BEGIN
            SET @StatusCode = 403;
            SET @ErrorCode  = 'FORBIDDEN';
            SET @Message    = N'You are not allowed to perform this operation.';
        END;
        -- =============================================================
        -- Step 4: Resolve the admin's society
        -- No NOLOCK: the society decides which tenant's data is shown.
        -- =============================================================
        IF @StatusCode = 200
        BEGIN
            SELECT @SocietyId = au.society_id
            FROM   dbo.Niv_Admin_Users AS au
            WHERE  au.admin_user_id = @AdminId
              AND  au.is_active     = 'A';
            IF @SocietyId IS NULL
            BEGIN
                -- Admin is inactive, deleted or has no society assigned.
                SET @StatusCode = 403;
                SET @ErrorCode  = 'ADMIN_INACTIVE';
                SET @Message    = N'Admin account is inactive or not linked to a society.';
            END;
        END;
        -- =============================================================
        -- Step 5: Read the roster
        -- The function returns its own envelope. Only its "data" array
        -- and total are taken, so the response is not wrapped twice.
        -- =============================================================
        IF @StatusCode = 200
        BEGIN
            SET @RosterJson = dbo.fn_Get_Guard_Duty_Roster_JSON(@SocietyId);
            IF ISNULL(JSON_VALUE(@RosterJson, '$.statusCode'), '') <> '200'
            BEGIN
                -- @SocietyId was already validated, so a non-200 here is an
                -- unexpected failure. THROW sends it to CATCH so it is logged.
                THROW 50001, 'fn_Get_Guard_Duty_Roster_JSON returned an unexpected status.', 1;
            END;
            SET @DataJson     = JSON_QUERY(@RosterJson, '$.data');
            SET @TotalRecords = ISNULL(TRY_CAST(JSON_VALUE(@RosterJson, '$.meta.totalRecords') AS INT), 0);
        END;
        -- =============================================================
        -- Step 6: Audit log (success path only)
        -- The roster itself is not stored, only a summary, to keep
        -- personal data and row size out of the audit table.
        -- =============================================================
        IF @StatusCode = 200
        BEGIN
            SET @AuditJson =
            (
                SELECT @TotalRecords AS totalRecords
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            );
            BEGIN TRANSACTION;
                INSERT INTO dbo.Niv_Admin_Audit_Logs
                (
                    admin_user_id,
                    society_id,
                    action,
                    module_name,
                    entity_type,
                    entity_id,
                    old_value_json,
                    new_value_json,
                    ip_address,
                    user_agent,
                    created_at
                )
                VALUES
                (
                    @AdminId,
                    @SocietyId,
                    'VIEW',                         -- read-only access
                    'Guard Duty',
                    'GUARD_DUTY_ROSTER',
                    NULL,                           -- list view: no single entity
                    NULL,                           -- nothing changed
                    @AuditJson,
                    @ip_address,
                    @user_agent,
                    @CurrentDate
                );
            COMMIT TRANSACTION;
            SET @Message = CASE WHEN @TotalRecords = 0
                                THEN N'No duty roster records found.'
                                ELSE N'Duty roster fetched successfully.'
                           END;
        END;
    END TRY
    BEGIN CATCH
        -- Roll back first, so the error log row below is never rolled back.
        -- XACT_STATE() also covers a transaction doomed by XACT_ABORT.
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        -- Return a generic message only. Internal details never reach the
        -- client; support finds them in Niv_Error_Log through the trace id.
        SET @StatusCode   = 500;
        SET @ErrorCode    = 'INTERNAL_SERVER_ERROR';
        SET @Message      = N'An unexpected error occurred. Please contact support with the trace id.';
        SET @DataJson     = NULL;
        SET @TotalRecords = 0;
        -- Log the error. A failure here must not hide the original error.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
            (
                trace_id,
                procedure_name,
                error_number,
                error_message,
                error_line,
                created_on
            )
            VALUES
            (
                @TraceId,
                ISNULL(ERROR_PROCEDURE(), OBJECT_NAME(@@PROCID)),
                ERROR_NUMBER(),
                ERROR_MESSAGE(),
                ERROR_LINE(),
                GETDATE()
            );
            SET @ErrorLogged = 1;
        END TRY
        BEGIN CATCH
            SET @ErrorLogged = 0;   -- logging failed; the 500 response is still returned
        END CATCH;
    END CATCH;
    -- =================================================================
    -- Final step: build and return the JSON envelope
    -- =================================================================
    SET @ResponseJson =
    (
        SELECT
            CASE WHEN @StatusCode = 200 THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS success,
            @StatusCode                                 AS statusCode,
            @ErrorCode                                  AS errorCode,
            @Message                                    AS message,
            JSON_QUERY(ISNULL(@DataJson, '[]'))         AS data,
            --@SocietyId                                  AS [meta.societyId],
            @TotalRecords                               AS [meta.totalRecords],
            @TraceId                                    AS [meta.traceId],
            @TimestampUtc                               AS [meta.timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS response;
END
GO
