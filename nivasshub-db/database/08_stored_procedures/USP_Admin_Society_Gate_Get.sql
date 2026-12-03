/****** Object:  StoredProcedure [dbo].[USP_Admin_Society_Gate_Get]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:        Venkata Ramana
-- Created by:    Venkata Ramana
-- Create date:   2026-10-31
-- Modified by:   Venkata Ramana
-- Modified date: 2026-10-31
-- Description:   Returns the active gate details of societies for the Register Guard
--                screen, wrapped in a standard JSON response envelope.
--                Flow:
--                  1. Validate input parameters                        (400)
--                  2. Validate the admin session                       (401)
--                  3. Authorize the role (ANY required permission)     (403)
--                  4. Resolve the society scope                        (403)
--                     * Super admin (AdminId = 21): all societies
--                     * Other admins: their own active society only
--                  5. Fetch gate details via dbo.fn_GetSocietyGateDetailsJson (404 / 500)
--                  6. Audit the successful read in Niv_Admin_Audit_Logs
--                  7. Return the JSON response envelope
--                Any unexpected error is rolled back, logged in Niv_Error_Log and
--                returned as HTTP 500 with a reference id (trace id) for support.
--
-- Parameters:
--                @session_token VARCHAR(1000) - Session token of the logged-in admin.
--                @ipadd         VARCHAR(100)  - Client IP address (max 45 characters).
--                @dinfo         VARCHAR(100)  - Client device / user-agent information.
--
-- Returns:       Single row, single column [response] (NVARCHAR(MAX)) containing JSON.
--
--                Success (200):
--                {
--                  "success": true,
--                  "statusCode": 200,
--                  "message": "Data retrieved successfully.",
--                  "data": {
--                    "societies": [
--                      {
--                        "societyId": 1,
--                        "societyName": "Green Meadows",
--                        "gates": [
--                          { "gateName": "North Gate", "gateType": "Entry", "locationName": "North Entrance" },
--                          { "gateName": "Main Gate",  "gateType": "Entry",
--                            "locationCoordinates": { "lat": 17.385044, "long": 78.486671 } }
--                        ]
--                      }
--                    ]
--                  }
--                }
--
--                Failure (400 / 401 / 403 / 404 / 500):
--                {
--                  "success": false,
--                  "statusCode": 403,
--                  "message": "You are not allowed to perform this operation.",
--                  "error": { "code": "FORBIDDEN", "referenceId": "<guid, 500 only>" }
--                }
--
-- HTTP status codes used:
--                200 OK                     - Data retrieved successfully.
--                400 Bad Request            - Missing / invalid input parameter.
--                401 Unauthorized           - Invalid or expired session.
--                403 Forbidden              - Role lacks permission / no society assigned.
--                404 Not Found              - No gate data found.
--                500 Internal Server Error  - Unexpected failure (logged in Niv_Error_Log).
--
-- Usage:
--                EXEC dbo.USP_Admin_Society_Gate_Get
--                     @session_token = 'abc123...',
--                     @ipadd         = '10.0.0.15',
--                     @dinfo         = 'Mozilla/5.0 (Windows NT 10.0)';
--
-- Change log:
-- ---------------------------------------------------------------------------
-- Date         Author            Description
-- ---------------------------------------------------------------------------
-- 2026-10-31   Venkata Ramana    Initial version.
-- 2026-10-31   Venkata Ramana    Added TRY...CATCH with explicit BEGIN / COMMIT /
--                                ROLLBACK TRANSACTION around the audit insert.
-- 2026-10-31   Venkata Ramana    Removed leftover SSMS template line
--                                (SELECT <@Param1, sysname, @p1>, ...) that caused a
--                                syntax error; the proc now returns the JSON response.
-- 2026-10-31   Venkata Ramana    Replaced copy-paste "Shift" naming with "Gate"
--                                (@ShiftsJson, messages, audit entity_type).
-- 2026-10-31   Venkata Ramana    Added Niv_Error_Log logging in CATCH with trace id.
-- 2026-10-31   Venkata Ramana    Standardized response envelope (success, statusCode,
--                                message, data, error) and HTTP status codes.
-- 2026-10-31   Venkata Ramana    Fixed session check: also denies when AdminId is NULL.
-- 2026-10-31   Venkata Ramana    Empty society list now returns 404 (was treated as 200).
-- ---------------------------------------------------------------------------
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Admin_Society_Gate_Get]
    @session_token VARCHAR(1000),   -- Session token
    @ipadd         VARCHAR(100),    -- Client IP address
    @dinfo         VARCHAR(100)     -- Client device / user-agent information
AS
BEGIN
    -- Suppress "rows affected" messages; roll back automatically on runtime errors.
    SET NOCOUNT ON;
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
    DECLARE @RoleId         BIGINT           = NULL;            -- Role of the session owner
    DECLARE @SocietyId      BIGINT           = NULL;            -- Society scope (NULL = all, super admin only)
    DECLARE @FnErrorCode    INT              = NULL;            -- Status returned by the session function
    DECLARE @FnErrorMsg     VARCHAR(500)     = NULL;            -- Message returned by the session function
    ---------------------------------------------------------------------
    -- Payloads
    ---------------------------------------------------------------------
    DECLARE @GatesJson      NVARCHAR(MAX)    = NULL;            -- Gate details payload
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
        -- Step 1: Normalize and validate input parameters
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
            IF @FnErrorCode IS NULL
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
            ELSE IF @AdminId IS NULL OR @RoleId IS NULL
            BEGIN
                -- Function said OK but did not identify the user: never trust it
                SET @StatusCode = 401;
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
        -- Step 5: Fetch the gate details (JSON built by the function)
        -----------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SET @GatesJson = dbo.fn_GetSocietyGateDetailsJson(@AdminId, @SocietyId);
            IF @GatesJson IS NULL OR LTRIM(RTRIM(@GatesJson)) = N''
               OR ISJSON(@GatesJson) = 0
            BEGIN
                -- The payload is unusable: treat it as a server-side fault.
                SET @StatusCode  = 500;
                SET @ReferenceId = NEWID();
                SET @Message     = N'Gate data is malformed.';
                SET @GatesJson   = NULL;
                -- Log it so support can trace the reference id
                INSERT INTO dbo.Niv_Error_Log
                       (trace_id, procedure_name, error_number, error_message, error_line, created_on)
                VALUES (@ReferenceId,
                        @ProcName,
                        NULL,
                        N'fn_GetSocietyGateDetailsJson returned an empty or invalid JSON payload.',
                        NULL,
                        @CurrentDate);
            END
            ELSE IF JSON_QUERY(@GatesJson, '$.societies[0]') IS NULL
            BEGIN
                -- Valid JSON but no society / gate data in scope
                SET @StatusCode = 404;
                SET @Message    = N'Gate data not found.';
                SET @GatesJson  = NULL;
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
                    'Gate',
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
        -- Undo any open transaction first, so the error log write below is not rolled back.
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        SET @ErrNumber   = ERROR_NUMBER();
        SET @ErrMessage  = ERROR_MESSAGE();
        SET @ErrLine     = ERROR_LINE();
        SET @ReferenceId = NEWID();
        -- Never expose internal error details to the client
        SET @StatusCode  = 500;
        SET @Message     = N'An unexpected error occurred. Please contact support with the reference id.';
        SET @GatesJson   = NULL;
        -- Logging must never mask the original error, so it has its own TRY...CATCH
        BEGIN TRY
            BEGIN TRANSACTION;
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@ReferenceId,
                    @ProcName,
                    @ErrNumber,
                    @ErrMessage,
                    @ErrLine,
                    GETDATE());
            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF @@TRANCOUNT > 0
                ROLLBACK TRANSACTION;
            -- Swallow: the client still receives the 500 response below.
        END CATCH
    END CATCH
    ---------------------------------------------------------------------
    -- Step 7: Build and return the JSON response envelope
    ---------------------------------------------------------------------
    SET @ErrorCode = CASE @StatusCode
                         WHEN 200 THEN NULL
                         WHEN 400 THEN N'BAD_REQUEST'
                         WHEN 401 THEN N'UNAUTHORIZED'
                         WHEN 403 THEN N'FORBIDDEN'
                         WHEN 404 THEN N'NOT_FOUND'
                         ELSE          N'INTERNAL_SERVER_ERROR'
                     END;
    -- FOR JSON PATH omits NULL values, so "data" appears only on success
    -- and "error" appears only on failure.
    SET @ResponseJson =
    (
        SELECT CAST(CASE WHEN @StatusCode = 200 THEN 1 ELSE 0 END AS BIT) AS success,
               @StatusCode               AS statusCode,
               @Message                  AS message,
               JSON_QUERY(@GatesJson)    AS data,
               @ErrorCode                AS [error.code],
               @ReferenceId              AS [error.referenceId]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    SELECT @ResponseJson AS response;
END
GO
