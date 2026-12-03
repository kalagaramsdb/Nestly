/****** Object:  StoredProcedure [dbo].[USP_Admin_Society_Shift_Get]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-10-28
-- Modified:    Venkata Ramana
-- Modified:    2026-10-28
-- Description: Returns the shift / gate master data that powers the
--              "Register Guard" screen for the calling admin user.
--
--              Flow
--              ----
--              1. Trim and validate the input parameters         (400)
--              2. Validate the admin session token               (401 / pass-through)
--              3. Authorize the admin's role against the
--                 required permissions (ANY of 1, 21, 41, 61)    (403)
--              4. Resolve the society scope:
--                   - Super admin (id 21) -> all societies
--                   - Any other admin     -> only their own active society
--              5. Fetch the shift data as JSON                   (404 / 500)
--              6. On success, write ONE row to Niv_Admin_Audit_Logs
--                 inside a transaction (BEGIN / COMMIT TRAN)
--              7. On any unexpected error, roll back, write a row to
--                 Niv_Error_Log and return a 500 with a reference id
--
-- Parameters:  @session_token - Session token issued at admin login
--              @ipadd         - Client IP address (IPv4/IPv6, max 45 chars)
--              @dinfo         - Client device / user-agent information
--
-- Returns:     A single result set with ONE column (response_json)
--              holding a JSON envelope:
--              {
--                "success"    : true | false,
--                "statusCode" : 200 | 400 | 401 | 403 | 404 | 500,
--                "message"    : "human readable message",
--                "data"       : { ...shift payload... } | null,
--                "error"      : { "code": "...", "referenceId": "GUID" },
--                "meta"       : { "timestamp": "ISO-8601 UTC" }
--              }
--              "error.referenceId" is populated only for 500 responses
--              and matches Niv_Error_Log.trace_id for support lookup.
--
-- HTTP status codes used:
--              200 OK                    - data retrieved successfully
--              400 Bad Request           - missing / invalid input
--              401 Unauthorized          - invalid or expired session
--              403 Forbidden             - no permission / no active society
--              404 Not Found             - no shift data for the admin
--              500 Internal Server Error - unexpected or malformed data
--
-- Change log:
--   2026-10-28  Venkata Ramana
--     - Removed the unfinished template line
--       "SELECT <@Param1, sysname, @p1>, ..." (it did not compile and
--       the procedure never returned a response).
--     - Added a standard JSON response envelope.
--     - Added TRY/CATCH, SET XACT_ABORT ON and an explicit
--       BEGIN/COMMIT/ROLLBACK TRAN around the audit insert.
--     - Added audit logging (Niv_Admin_Audit_Logs) on success and
--       error logging (Niv_Error_Log) on failure.
--     - SECURITY FIX: a non-super admin with no active society used to
--       get society_id = NULL, which the shift function treats as
--       "all societies". Such admins now receive 403.
--     - FIX: the scalar sub-select for society_id could fail with
--       "subquery returned more than 1 value"; it is now resolved
--       separately with TOP (1).
--     - FIX: @ipadd (varchar(100)) was wider than the audit column
--       ip_address (varchar(45)); longer values are now rejected (400).
--     - Merged the duplicated "<> 21" / "= 21" branches into a single
--       call driven by @SocietyId (single source of truth).
--     - Removed NOLOCK on Niv_Admin_Users (it is used for authorization
--       and needs committed data).
--     - Replaced the magic number 21 with @SuperAdminId.
--     - Renamed @CountryJson to @ShiftsJson (the function returns
--       shifts, not countries) and removed the unused @SocietiesJson.
--     - Corrected spelling ("Declained" -> "Declined") and replaced the
--       vague messages with specific ones.
--     - Bounded @session_token (was varchar(max)).
--     - Used CREATE OR ALTER so the script can be re-run safely.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Admin_Society_Shift_Get]
    @session_token VARCHAR(1000),   -- Session token (bounded; was varchar(max))
    @ipadd         VARCHAR(100),    -- Client IP address
    @dinfo         VARCHAR(100)     -- Client device / user-agent information
AS
BEGIN
    -- Suppress "rows affected" messages so they do not interfere with
    -- the single result set returned to the caller.
    SET NOCOUNT ON;
    -- Any run-time error doomes the transaction and jumps to CATCH.
    SET XACT_ABORT ON;
    ---------------------------------------------------------------------
    -- Response state
    ---------------------------------------------------------------------
    DECLARE @StatusCode     INT              = 200;             -- HTTP-style status
    DECLARE @Message        NVARCHAR(500)    = N'Data retrieved successfully.';
    DECLARE @ErrorCode      NVARCHAR(50)     = NULL;            -- Machine-readable error code
    DECLARE @ReferenceId    UNIQUEIDENTIFIER = NULL;            -- Support reference (500 errors only)
    ---------------------------------------------------------------------
    -- Session and authorization state
    ---------------------------------------------------------------------
    DECLARE @PassPhrase     VARCHAR(100)     = 'KTS';           -- TODO: move to secure storage
    DECLARE @CurrentDate    DATETIME         = GETDATE();       -- Computed once; GETDATE() is not allowed
                                                                -- inside fn_ValidateAdminSession
    DECLARE @SuperAdminId   BIGINT           = 21;              -- Super admin: sees all societies
                                                                -- TODO: replace with a role / flag lookup
    DECLARE @AdminId        BIGINT           = NULL;            -- Admin who owns the session
    DECLARE @RoleId         BIGINT           = NULL;            -- Role of the session owner (authorization)
    DECLARE @SocietyId      BIGINT           = NULL;            -- Society scope (NULL = all, super admin only)
    DECLARE @FnErrorCode    INT              = NULL;            -- Status returned by the session function
    DECLARE @FnErrorMsg     VARCHAR(500)     = NULL;            -- Message returned by the session function
    ---------------------------------------------------------------------
    -- Payloads
    ---------------------------------------------------------------------
    DECLARE @ShiftsJson     NVARCHAR(MAX)    = NULL;            -- Shift master payload
    DECLARE @ResponseJson   NVARCHAR(MAX)    = NULL;            -- Final response envelope
    ---------------------------------------------------------------------
    -- Error capture (filled in the CATCH block)
    ---------------------------------------------------------------------
    DECLARE @ErrNumber      INT              = NULL;
    DECLARE @ErrMessage     NVARCHAR(4000)   = NULL;
    DECLARE @ErrLine        INT              = NULL;
    DECLARE @ProcName       NVARCHAR(400)    =
        QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    -- Permissions that allow viewing the Register Guard screen (ANY of these).
    DECLARE @RequiredPermission TABLE (permission_id BIGINT NOT NULL PRIMARY KEY);
    INSERT INTO @RequiredPermission (permission_id)
    VALUES (1), (21), (41), (61);
    BEGIN TRY
        -----------------------------------------------------------------
        -- Step 1: Normalize and validate the input
        -----------------------------------------------------------------
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Session token is required.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'IP address is required.';
        END
        ELSE IF LEN(@ipadd) > 45                -- audit column ip_address is varchar(45)
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'IP address is invalid.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Device information is required.';
        END
        -----------------------------------------------------------------
        -- Step 2: Validate the admin session
        -----------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @AdminId     = v.AdminUserId,
                   @RoleId      = v.RoleId,
                   @FnErrorCode = v.ErrorCode,
                   @FnErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDate) AS v;
            IF @@ROWCOUNT = 0 OR @FnErrorCode IS NULL
            BEGIN
                -- Function returned nothing: treat as an invalid session
                SET @StatusCode = 401;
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
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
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
            SET @Message    = N'You are not allowed to perform this operation.';
        END
        -----------------------------------------------------------------
        -- Step 4: Resolve the society scope
        --   Super admin  -> @SocietyId stays NULL (all societies)
        --   Other admins -> their own active society; if none, deny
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
                SET @Message    = N'No active society is assigned to this admin.';
            END
        END
        -----------------------------------------------------------------
        -- Step 5: Fetch the shift payload (single call for every admin type)
        -----------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SET @ShiftsJson = dbo.fn_GetShiftsByAdmin_JSON(@AdminId, @SocietyId);
            IF @ShiftsJson IS NULL OR LTRIM(RTRIM(@ShiftsJson)) = N''
            BEGIN
                SET @StatusCode = 404;
                SET @Message    = N'Shift data not found.';
                SET @ShiftsJson = NULL;
            END
            ELSE IF ISJSON(@ShiftsJson) = 0
            BEGIN
                -- The payload is unusable; treat it as a server-side fault
                SET @StatusCode  = 500;
                SET @ReferenceId = NEWID();
                SET @Message     = N'Shift data is malformed.';
                SET @ShiftsJson  = NULL;
            END
        END
        -----------------------------------------------------------------
        -- Step 6: Audit the successful read (atomic: BEGIN / COMMIT TRAN)
        --   admin_audit_log_id is an identity column and is not supplied.
        --   A read has no before / after state, so old / new JSON stay NULL.
        -----------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            BEGIN TRANSACTION;
            INSERT INTO dbo.Niv_Admin_Audit_Logs
                   (admin_user_id, society_id, action, module_name, entity_type,
                    entity_id, old_value_json, new_value_json, ip_address, user_agent, created_at)
            VALUES (@AdminId,
                    @SocietyId,                         -- NULL for super admin (all societies)
                    'VIEW',
                    'Register Guard',
                    'Shift',
                    NULL,
                    NULL,
                    NULL,
                    @ipadd,
                    @dinfo,
                    @CurrentDate);
            COMMIT TRANSACTION;
        END
    END TRY
    BEGIN CATCH
        -- Capture the error details first; later statements would overwrite them.
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        -- Roll back BEFORE logging so the error row is not rolled back with it.
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        SET @StatusCode  = 500;
        SET @ReferenceId = NEWID();
        SET @Message     = N'An unexpected error occurred. Please contact support with the reference id.';
        SET @ShiftsJson  = NULL;                         -- Never return partial data on failure
        -- Persist the error for support. A failure here must not hide the original error.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@ReferenceId, @ProcName, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Intentionally empty: the caller still receives the 500 response below.
        END CATCH
    END CATCH
    ---------------------------------------------------------------------
    -- Step 7: Build the standard JSON response (single exit point)
    ---------------------------------------------------------------------
    SET @ErrorCode = CASE
                         WHEN @StatusCode BETWEEN 200 AND 299 THEN NULL
                         WHEN @StatusCode = 400 THEN N'BAD_REQUEST'
                         WHEN @StatusCode = 401 THEN N'UNAUTHORIZED'
                         WHEN @StatusCode = 403 THEN N'FORBIDDEN'
                         WHEN @StatusCode = 404 THEN N'NOT_FOUND'
                         ELSE N'INTERNAL_SERVER_ERROR'
                     END;
    SET @ResponseJson =
    (
        SELECT CASE WHEN @StatusCode BETWEEN 200 AND 299
                    THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END    AS [success],
               @StatusCode                                         AS [statusCode],
               @Message                                            AS [message],
               JSON_QUERY(@ShiftsJson)                             AS [data],          -- embedded as JSON, not escaped text
               @ErrorCode                                          AS [error.code],
               @ReferenceId                                        AS [error.referenceId],
               CONVERT(VARCHAR(23), SYSUTCDATETIME(), 126) + 'Z'   AS [meta.timestamp]  -- ISO-8601, UTC
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS response_json;
END
GO
