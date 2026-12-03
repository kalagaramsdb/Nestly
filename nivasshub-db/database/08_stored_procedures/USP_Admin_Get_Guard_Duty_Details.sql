/****** Object:  StoredProcedure [dbo].[USP_Admin_Get_Guard_Duty_Details]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-10-29
-- Modified:
-- Modified:
-- Description: Returns the guard duty details (shift master payload) for the
--              Register Guard screen of the admin portal.
--
--              Flow:
--                1. Validate and trim the input parameters.
--                2. Validate the admin session token (fn_ValidateAdminSession).
--                3. Authorize the session role (ANY one of the required permissions).
--                4. Resolve the society scope (super admin = all societies).
--                5. Fetch the payload (Fn_Get_Society_Details) and validate it.
--                6. On success (200) write a row to Niv_Admin_Audit_Logs.
--                7. On any unexpected error write a row to Niv_Error_Log,
--                   roll back, and return a generic 500 response with a traceId.
--
-- Parameters:  @session_token  VARCHAR(1000)  Admin session token (required).
--              @ipadd          VARCHAR(100)    Client IP address, max 45 chars (required).
--              @dinfo          VARCHAR(100)    Client device / user-agent (required).
--
-- Returns:     One result set, one row, one column [Response] holding a JSON envelope:
--              {
--                "success"   : true | false,
--                "statusCode": 200 | 400 | 401 | 403 | 404 | 500,
--                "message"   : "Human readable message",
--                "data"      : { ... } | null,        -- payload on 200, otherwise null
--                "error"     : { "code": "...", "traceId": "GUID|null" } | null,
--                "timestamp" : "2026-10-29T10:15:30.1234567Z"   -- UTC, ISO 8601
--              }
--
-- HTTP status codes used:
--              200 OK                     Data retrieved successfully.
--              400 Bad Request            Missing or invalid input parameter.
--              401 Unauthorized           Session invalid or expired.
--              403 Forbidden              Role lacks permission / no active society.
--              404 Not Found              No guard duty data for the scope.
--              500 Internal Server Error  Unexpected fault (logged; traceId returned).
--
-- Change log:
--   Date         Author           Description
--   -----------  ---------------  ---------------------------------------------
--   2026-10-29   Venkata Ramana   Rewritten: TRY/CATCH with transaction, JSON
--                                 response envelope, audit logging, error
--                                 logging, bug fixes (see BUG FIXES below).
--
-- BUG FIXES in this version:
--   1. Template leftover "SELECT <@Param1, sysname, @p1> ..." removed (invalid
--      syntax; the procedure could not compile and returned nothing).
--   2. NULL @AdminId made "@AdminId <> @SuperAdminId" evaluate to UNKNOWN, which
--      skipped the society lookup and left @SocietyId NULL ("all societies").
--      That was a data leak; a NULL @AdminId is now rejected with 401.
--   3. @@ROWCOUNT is now captured immediately after the session-function call.
--   4. Stale/unset function output values are reset before each call.
--   5. Variable and message names corrected (@ShiftsJson -> @GuardDutyJson),
--      and misspelt words fixed ("retrived", "Cahnge", "indetation").
--   6. The 500 path used to create a reference id that was never stored; it is
--      now written to Niv_Error_Log so support can trace it.
--   7. No transaction / error handling existed; added XACT_ABORT, TRY/CATCH,
--      BEGIN TRAN / COMMIT and a safe ROLLBACK.
--   8. Raw SQL error text is never returned to the client any more.
--
-- BCNF / NORMALIZATION NOTES (no schema change is made by this procedure):
--   * Permission ids (3, 23, 43, 63) and the super admin id (21) are hard-coded.
--     They are facts about screens and roles, not about this procedure, so they
--     belong in tables, for example:
--         Niv_Screen_Permissions (screen_code, permission_id)  PK (screen_code, permission_id)
--         Niv_Roles.is_super_admin BIT
--     Replace @RequiredPermission and @SuperAdminId with lookups on those tables.
--   * The society is read once from Niv_Admin_Users (single source of truth);
--     nothing derived (role name, society name) is stored or copied here.
--   * Audit and error tables are append-only and hold only values that depend
--     on the whole key (admin_audit_log_id / error_log_id).
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Admin_Get_Guard_Duty_Details]
    @session_token VARCHAR(1000),   -- Session token (bounded; was VARCHAR(MAX))
    @ipadd         VARCHAR(100),    -- Client IP address
    @dinfo         VARCHAR(100)     -- Client device / user-agent information
AS
BEGIN
    -- NOCOUNT: suppress "rows affected" messages so they do not interfere with the result set.
    -- XACT_ABORT: any runtime error dooms the transaction so it is always rolled back cleanly.
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    ---------------------------------------------------------------------
    -- Response state
    ---------------------------------------------------------------------
    DECLARE @StatusCode      INT              = 200;                         -- HTTP-style status
    DECLARE @Message         NVARCHAR(500)    = N'Data retrieved successfully.';
    DECLARE @ErrorCode       NVARCHAR(50)     = NULL;                        -- Machine-readable error code
    DECLARE @TraceId         UNIQUEIDENTIFIER = NULL;                        -- Support reference (500 errors only)
    ---------------------------------------------------------------------
    -- Session and authorization state
    ---------------------------------------------------------------------
    DECLARE @PassPhrase      VARCHAR(100)     = 'KTS';                       -- TODO: move to secure storage
    DECLARE @CurrentDate     DATETIME         = GETDATE();                   -- Computed once; GETDATE() is not allowed
                                                                             -- inside fn_ValidateAdminSession
    DECLARE @SuperAdminId    BIGINT           = 21;                          -- Super admin: sees all societies
                                                                             -- TODO: replace with a role / flag lookup
    DECLARE @AdminId         BIGINT           = NULL;                        -- Admin who owns the session
    DECLARE @RoleId          BIGINT           = NULL;                        -- Role of the session owner (authorization)
    DECLARE @SocietyId       BIGINT           = NULL;                        -- Society scope (NULL = all, super admin only)
    DECLARE @FnErrorCode     INT              = NULL;                        -- Status returned by the session function
    DECLARE @FnErrorMsg      VARCHAR(500)     = NULL;                        -- Message returned by the session function
    DECLARE @RowsReturned    INT              = 0;                           -- Row count from the session function
    ---------------------------------------------------------------------
    -- Payloads
    ---------------------------------------------------------------------
    DECLARE @GuardDutyJson   NVARCHAR(MAX)    = NULL;                        -- Guard duty / shift master payload
    DECLARE @ErrorJson       NVARCHAR(MAX)    = NULL;                        -- "error" node of the envelope
    DECLARE @ResponseJson    NVARCHAR(MAX)    = NULL;                        -- Final response envelope
    ---------------------------------------------------------------------
    -- Error capture (filled in the CATCH block)
    ---------------------------------------------------------------------
    DECLARE @ErrNumber       INT              = NULL;
    DECLARE @ErrMessage      NVARCHAR(4000)   = NULL;
    DECLARE @ErrLine         INT              = NULL;
    DECLARE @ProcName        NVARCHAR(400)    =
        QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    ---------------------------------------------------------------------
    -- Permissions that allow viewing the Register Guard screen (ANY of these)
    ---------------------------------------------------------------------
    DECLARE @RequiredPermission TABLE (permission_id BIGINT NOT NULL PRIMARY KEY);
    INSERT INTO @RequiredPermission (permission_id)
    VALUES (3), (23), (43), (63);
    BEGIN TRY
        BEGIN TRANSACTION;
        -----------------------------------------------------------------
        -- Step 1: Normalize and validate input parameters
        -----------------------------------------------------------------
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = N'SESSION_TOKEN_REQUIRED';
            SET @Message    = N'Session token is required.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = N'IP_ADDRESS_REQUIRED';
            SET @Message    = N'IP address is required.';
        END
        ELSE IF LEN(@ipadd) > 45                -- audit column ip_address is VARCHAR(45)
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = N'IP_ADDRESS_INVALID';
            SET @Message    = N'IP address is invalid.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = N'DEVICE_INFO_REQUIRED';
            SET @Message    = N'Device information is required.';
        END
        -----------------------------------------------------------------
        -- Step 2: Validate the session
        -----------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            -- Reset outputs so a previous value can never be mistaken for a fresh result
            SET @AdminId     = NULL;
            SET @RoleId      = NULL;
            SET @FnErrorCode = NULL;
            SET @FnErrorMsg  = NULL;
            SELECT TOP (1)
                   @AdminId     = v.AdminUserId,
                   @RoleId      = v.RoleId,
                   @FnErrorCode = v.ErrorCode,
                   @FnErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDate) AS v;
            SET @RowsReturned = @@ROWCOUNT;     -- Capture immediately, before any other statement
            IF @RowsReturned = 0 OR @FnErrorCode IS NULL
            BEGIN
                -- Function returned nothing: treat as an invalid session
                SET @StatusCode = 401;
                SET @ErrorCode  = N'SESSION_INVALID';
                SET @Message    = N'Invalid or expired session.';
            END
            ELSE IF @FnErrorCode <> 200
            BEGIN
                -- Pass through the function's verdict (e.g. 401 expired),
                -- but never let an out-of-range value leak out as an HTTP code.
                SET @StatusCode = CASE WHEN @FnErrorCode BETWEEN 400 AND 599
                                       THEN @FnErrorCode
                                       ELSE 401
                                  END;
                SET @ErrorCode  = N'SESSION_VALIDATION_FAILED';
                SET @Message    = ISNULL(CONVERT(NVARCHAR(500), @FnErrorMsg), N'Session validation failed.');
            END
            ELSE IF @AdminId IS NULL OR @RoleId IS NULL
            BEGIN
                -- BUG FIX: a "valid" session without an admin or role must not continue.
                -- A NULL admin id would bypass the society restriction further down.
                SET @StatusCode = 401;
                SET @ErrorCode  = N'SESSION_INVALID';
                SET @Message    = N'Invalid or expired session.';
            END
        END
        -----------------------------------------------------------------
        -- Step 3: Authorize the role (ANY required permission is enough)
        -----------------------------------------------------------------
        IF @StatusCode = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Role_Permissions AS rp          -- No NOLOCK: authorization needs committed data
                                  INNER JOIN @RequiredPermission AS rq
                                          ON rq.permission_id = rp.permission_id
                           WHERE  rp.role_id = @RoleId)
        BEGIN
            SET @StatusCode = 403;
            SET @ErrorCode  = N'FORBIDDEN';
            SET @Message    = N'You are not allowed to perform this operation.';
        END
        -----------------------------------------------------------------
        -- Step 4: Resolve the society scope (super admin sees all societies)
        -----------------------------------------------------------------
        IF @StatusCode = 200 AND @AdminId <> @SuperAdminId
        BEGIN
            SELECT TOP (1)
                   @SocietyId = au.society_id
            FROM   dbo.Niv_Admin_Users AS au            -- No NOLOCK: used for authorization
            WHERE  au.admin_user_id = @AdminId
              AND  au.is_active     = 'A';
            -- NULL here would otherwise be read as "all societies" - deny instead.
            IF @SocietyId IS NULL
            BEGIN
                SET @StatusCode = 403;
                SET @ErrorCode  = N'SOCIETY_NOT_ASSIGNED';
                SET @Message    = N'No active society is assigned to this admin.';
            END
        END
        -----------------------------------------------------------------
        -- Step 5: Fetch and validate the guard duty payload
        -----------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SET @GuardDutyJson = dbo.Fn_Get_Society_Details(@AdminId, @SocietyId);
            IF @GuardDutyJson IS NULL OR LTRIM(RTRIM(@GuardDutyJson)) = N''
            BEGIN
                SET @StatusCode    = 404;
                SET @ErrorCode     = N'GUARD_DUTY_NOT_FOUND';
                SET @Message       = N'Guard duty data not found.';
                SET @GuardDutyJson = NULL;
            END
            ELSE IF ISJSON(@GuardDutyJson) = 0
            BEGIN
                -- The payload is unusable; treat it as a server-side fault and log it
                -- so the traceId returned to the client can be found by support.
                SET @StatusCode    = 500;
                SET @ErrorCode     = N'INTERNAL_SERVER_ERROR';
                SET @TraceId       = NEWID();
                SET @Message       = N'An unexpected error occurred. Please contact support with the trace id.';
                SET @GuardDutyJson = NULL;
                INSERT INTO dbo.Niv_Error_Log
                       (trace_id, procedure_name, error_number, error_message, error_line, created_on)
                VALUES (@TraceId, @ProcName, NULL,
                        N'Fn_Get_Society_Details returned malformed JSON.', NULL, GETDATE());
            END
        END
        -----------------------------------------------------------------
        -- Step 6: Audit the successful read (200 only)
        -- admin_audit_log_id is an identity column, so it is not inserted.
        -----------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            INSERT INTO dbo.Niv_Admin_Audit_Logs
                   (admin_user_id, society_id, action, module_name, entity_type,
                    entity_id, old_value_json, new_value_json, ip_address, user_agent, created_at)
            VALUES (@AdminId,                       -- who
                    @SocietyId,                     -- scope (NULL = super admin / all societies)
                    'GET_GUARD_DUTY_DETAILS',       -- action      (VARCHAR(50))
                    'Guard Duty',                   -- module_name (VARCHAR(100))
                    'GUARD_DUTY',                   -- entity_type (VARCHAR(50))
                    NULL,                           -- entity_id: read of a list, no single entity
                    NULL,                           -- old_value_json: read-only operation
                    NULL,                           -- new_value_json: read-only operation
                    @ipadd,                         -- ip_address  (VARCHAR(45), validated above)
                    @dinfo,                         -- user_agent
                    @CurrentDate);                  -- created_at
        END
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        -----------------------------------------------------------------
        -- Capture error details first, before any other statement resets them
        -----------------------------------------------------------------
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        -- Roll back BEFORE logging, otherwise the log row would be rolled back too
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        SET @StatusCode    = 500;
        SET @ErrorCode     = N'INTERNAL_SERVER_ERROR';
        SET @TraceId       = NEWID();
        SET @GuardDutyJson = NULL;
        -- Never expose raw SQL error text to the client
        SET @Message       = N'An unexpected error occurred. Please contact support with the trace id.';
        -- Logging must never hide the original failure, so it has its own TRY/CATCH
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@TraceId, @ProcName, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Swallow: the client still receives the 500 response below
        END CATCH
    END CATCH
    ---------------------------------------------------------------------
    -- Build the JSON response envelope
    ---------------------------------------------------------------------
    IF @StatusCode <> 200
    BEGIN
        -- Fallback code when a branch did not set a specific one
        IF @ErrorCode IS NULL
            SET @ErrorCode = CASE @StatusCode
                                 WHEN 400 THEN N'BAD_REQUEST'
                                 WHEN 401 THEN N'UNAUTHORIZED'
                                 WHEN 403 THEN N'FORBIDDEN'
                                 WHEN 404 THEN N'NOT_FOUND'
                                 ELSE          N'INTERNAL_SERVER_ERROR'
                             END;
        SET @ErrorJson = (SELECT @ErrorCode AS code,
                                 @TraceId   AS traceId
                          FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES);
    END
    SET @ResponseJson = (SELECT CASE WHEN @StatusCode = 200 THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS success,
                                @StatusCode                                                                AS statusCode,
                                @Message                                                                   AS message,
                                JSON_QUERY(@GuardDutyJson)                                                 AS [data],
                                JSON_QUERY(@ErrorJson)                                                     AS [error],
                                CONVERT(VARCHAR(33), SYSUTCDATETIME(), 127) + 'Z'                          AS [timestamp]
                         FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES);
    SELECT @ResponseJson AS Response;
END
GO
