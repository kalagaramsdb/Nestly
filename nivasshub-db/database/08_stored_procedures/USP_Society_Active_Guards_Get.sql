/****** Object:  StoredProcedure [dbo].[USP_Society_Active_Guards_Get]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  17-Nov-2026
-- Modified by:  
-- Modified on:  
-- Description:  Returns the active societies, their active vendors and the
--               active security guards of each vendor for the logged-in admin,
--               as a single JSON response envelope.
--
--               Flow:
--                 1. Validate the input (session token).
--                 2. Authenticate the session (dbo.fn_ValidateAdminSession).
--                 3. Authorize the role (needs ANY of permission ids 3, 23, 43, 63).
--                 4. Resolve the society scope:
--                      * Admin 21 (super admin) : all active societies.
--                      * Any other admin        : only the society mapped to the
--                                                 admin in dbo.Niv_Admin_Users.
--                    Then fetch the data from dbo.FN_Society_Active_Guards_JSON.
--                 5. On HTTP 200 only, write a VIEW record to
--                    dbo.Niv_Admin_Audit_Logs (inside the same transaction).
--                 6. On any unexpected error, roll back, write the error to
--                    dbo.Niv_Error_Log and return a 500 with a reference id
--                    (the trace_id in the error log). Internal error details are
--                    never returned to the caller.
--
-- Parameters:   @session_token VARCHAR(512) : Admin session token (required).
--               @ip_address    VARCHAR(45)  : Caller IP address, audit log only (optional).
--               @user_agent    VARCHAR(500) : Caller user agent, audit log only (optional).
--
-- Returns:      Single-row, single-column result set (ResponseJson, NVARCHAR(MAX)).
--               Envelope: { success, statusCode, message, data, referenceId, timestamp }
--
--               HTTP status codes used:
--                 200 OK                    : Request succeeded (data may be an empty list).
--                 400 Bad Request           : Session token missing.
--                 401 Unauthorized          : Session invalid or expired.
--                 403 Forbidden             : Role lacks permission, or the admin is
--                                             not mapped to an active society.
--                 500 Internal Server Error : Unexpected failure. referenceId is returned.
--
--               data[] = society -> vendors[] -> staffDetails[]
--
-- Usage:        EXEC dbo.USP_Society_Active_Guards_Get
--                   @session_token = 'abc123',
--                   @ip_address    = '10.0.0.5',
--                   @user_agent    = 'Mozilla/5.0';
--
-- Depends on:   dbo.fn_ValidateAdminSession, dbo.FN_Society_Active_Guards_JSON,
--               dbo.Niv_Role_Permissions, dbo.Niv_Admin_Users,
--               dbo.Niv_Admin_Audit_Logs, dbo.Niv_Error_Log
--
-- Requires:     SQL Server 2016 SP1 or later (CREATE OR ALTER, JSON, THROW).
--
-- Change log
-- ---------------------------------------------------------------------------
-- Date         | Author          | Ticket | Description
-- ---------------------------------------------------------------------------
-- 17-Nov-2026  | Venkata Ramana  |        | Initial version.
-- 
-- 
-- ---------------------------------------------------------------------------
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Society_Active_Guards_Get]
    @session_token VARCHAR(512),
    @ip_address    VARCHAR(45)  = NULL,
    @user_agent    VARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;      -- Any runtime error dooms the transaction and jumps to CATCH
    ----------------------------------------------------------------------
    -- Response variables
    ----------------------------------------------------------------------
    DECLARE @StatusCode      INT              = 200;               -- HTTP status code of the response
    DECLARE @Message         NVARCHAR(500)    = N'Success';        -- Response message
    DECLARE @ReferenceId     UNIQUEIDENTIFIER = NULL;              -- Support reference (500 errors only)
    DECLARE @DataJson        NVARCHAR(MAX)    = NULL;              -- Societies payload
    DECLARE @ResponseJson    NVARCHAR(MAX)    = NULL;              -- Final response envelope
    ----------------------------------------------------------------------
    -- Business variables
    ----------------------------------------------------------------------
    DECLARE @SuperAdminId    BIGINT           = 21;                -- Admin id that can see all societies
    DECLARE @AdminUserId     BIGINT           = NULL;              -- Logged-in admin (from the session)
    DECLARE @SocietyId       BIGINT           = NULL;              -- Society scope (NULL = all, super admin only)
    DECLARE @RoleId          BIGINT           = NULL;              -- Role of the session owner
    DECLARE @FnResponseJson  NVARCHAR(MAX)    = NULL;              -- Raw output of the data function
    DECLARE @FnStatusCode    INT              = NULL;              -- Code inside the data function output
    DECLARE @SocietyCount    INT              = 0;                 -- Number of societies returned
    DECLARE @AuditJson       NVARCHAR(MAX)    = NULL;              -- new_value_json for the audit log
    ----------------------------------------------------------------------
    -- Session validation variables
    ----------------------------------------------------------------------
    DECLARE @PassPhrase      VARCHAR(100)     = 'KTS';             -- TODO: move to secure storage (never hard-code secrets)
    DECLARE @CurrentDate     DATETIME         = GETDATE();         -- Computed once; GETDATE() is not allowed inside
                                                                   -- fn_ValidateAdminSession
    DECLARE @SessionErrCode  INT              = NULL;              -- Status returned by the session function
    DECLARE @SessionErrMsg   VARCHAR(500)     = NULL;              -- Message returned by the session function
    DECLARE @SessionRows     INT              = 0;                 -- Rows returned by the session function
    ----------------------------------------------------------------------
    -- Error details (captured in CATCH, logged only, never returned)
    ----------------------------------------------------------------------
    DECLARE @ErrNumber       INT              = NULL;
    DECLARE @ErrMessage      NVARCHAR(4000)   = NULL;
    DECLARE @ErrLine         INT              = NULL;
    DECLARE @ProcedureName   NVARCHAR(400)    = QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID))
                                                + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    ----------------------------------------------------------------------
    -- Permissions that allow viewing the society guards screen (ANY of these)
    ----------------------------------------------------------------------
    DECLARE @RequiredPermission TABLE
    (
        permission_id BIGINT NOT NULL PRIMARY KEY
    );
    INSERT INTO @RequiredPermission (permission_id)
    VALUES (3), (23), (43), (63);
    BEGIN TRY
        BEGIN TRANSACTION;
        --------------------------------------------------------------
        -- Step 1: Input validation
        --------------------------------------------------------------
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 400;      -- Bad Request
            SET @Message    = N'Session token is required.';
        END
        --------------------------------------------------------------
        -- Step 2: Session validation (authentication)
        --------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @AdminUserId    = v.AdminUserId,
                   @RoleId         = v.RoleId,
                   @SessionErrCode = v.ErrorCode,
                   @SessionErrMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDate) AS v;
            SET @SessionRows = @@ROWCOUNT;      -- Capture immediately; the next statement would reset it
            IF @SessionRows = 0 OR @SessionErrCode IS NULL
            BEGIN
                -- Function returned nothing: treat as an invalid session
                SET @StatusCode = 401;          -- Unauthorized
                SET @Message    = N'Invalid or expired session.';
            END
            ELSE IF @SessionErrCode <> 200
            BEGIN
                -- Pass through the function's verdict (for example 401 expired)
                SET @StatusCode = @SessionErrCode;
                SET @Message    = ISNULL(@SessionErrMsg, N'Session validation failed.');
            END
            ELSE IF @AdminUserId IS NULL
            BEGIN
                -- Session says OK but returned no admin: never continue without an identity
                SET @StatusCode = 401;          -- Unauthorized
                SET @Message    = N'Invalid or expired session.';
            END
        END
        --------------------------------------------------------------
        -- Step 3: Authorization (role must hold at least one permission)
        --------------------------------------------------------------
        IF @StatusCode = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Role_Permissions AS rp       -- No NOLOCK: authorization needs committed data
                                  INNER JOIN @RequiredPermission AS rq
                                          ON rq.permission_id = rp.permission_id
                           WHERE  rp.role_id = @RoleId)
        BEGIN
            SET @StatusCode = 403;              -- Forbidden
            SET @Message    = N'You are not allowed to perform this operation.';
        END
        --------------------------------------------------------------
        -- Step 4a: Resolve the society scope
        --          Super admin : all societies (@SocietyId stays NULL)
        --          Other admin : only the society mapped to the admin
        --------------------------------------------------------------
        IF @StatusCode = 200 AND @AdminUserId <> @SuperAdminId
        BEGIN
            SELECT @SocietyId = au.society_id
            FROM   dbo.Niv_Admin_Users AS au                           -- No NOLOCK: scope drives data access
            WHERE  au.admin_user_id = @AdminUserId
              AND  au.is_active     = 'A';
            IF @SocietyId IS NULL
            BEGIN
                SET @StatusCode = 403;          -- Forbidden
                SET @Message    = N'No active society is mapped to this admin user.';
            END
        END
        --------------------------------------------------------------
        -- Step 4b: Fetch and validate the society data
        --------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            -- The function is table-valued: read it with SELECT, not with SET.
            -- The real admin id is passed so a non-super admin can never see all societies.
            SELECT @FnResponseJson = f.ResponseJson
            FROM   dbo.FN_Society_Active_Guards_JSON(CAST(@AdminUserId AS INT),
                                                     CAST(@SocietyId   AS INT)) AS f;
            IF @FnResponseJson IS NULL OR ISJSON(@FnResponseJson) = 0
                THROW 50001, N'Data source returned empty or malformed JSON.', 1;
            SET @FnStatusCode = TRY_CAST(JSON_VALUE(@FnResponseJson, '$.code') AS INT);
            IF @FnStatusCode IS NULL OR @FnStatusCode NOT IN (200, 404)
                THROW 50002, N'Data source returned an unexpected status code.', 1;
            -- Unwrap the function envelope; the procedure builds its own envelope
            SET @DataJson     = ISNULL(JSON_QUERY(@FnResponseJson, '$.data'), N'[]');
            SET @SocietyCount = ISNULL(TRY_CAST(JSON_VALUE(@FnResponseJson, '$.meta.totalSocieties') AS INT), 0);
            IF @FnStatusCode = 404
                SET @Message = N'No active societies found.';          -- Valid outcome: 200 with an empty list
            ELSE
                SET @Message = N'Societies retrieved successfully.';
        END
        --------------------------------------------------------------
        -- Step 5: Audit log (HTTP 200 only)
        --         Only counts are stored; decrypted names and phone
        --         numbers must never be written to the audit log.
        --------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SET @AuditJson =
            (
                SELECT @StatusCode   AS statusCode,
                       @SocietyCount AS societyCount
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            );
            INSERT INTO dbo.Niv_Admin_Audit_Logs
                   (admin_user_id, society_id, action, module_name, entity_type,
                    entity_id, old_value_json, new_value_json, ip_address, user_agent, created_at)
            VALUES (@AdminUserId, @SocietyId, 'VIEW', 'Society Guards', 'Society',
                    @SocietyId, NULL, @AuditJson, @ip_address, @user_agent, @CurrentDate);
        END
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        -- Roll back any open transaction (XACT_STATE() = -1 means it cannot be committed)
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @ErrNumber   = ERROR_NUMBER();
        SET @ErrMessage  = LEFT(ERROR_MESSAGE(), 4000);
        SET @ErrLine     = ERROR_LINE();
        SET @StatusCode  = 500;             -- Internal Server Error
        SET @ReferenceId = NEWID();         -- Support reference = trace_id in Niv_Error_Log
        SET @Message     = N'An unexpected error occurred. Please contact support with the reference id.';
        SET @DataJson    = NULL;
        -- Log after the rollback, otherwise the log row would be rolled back too.
        -- A logging failure must never hide the original error from the response.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@ReferenceId, @ProcedureName, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Intentionally ignored: the caller still receives the 500 envelope with the reference id.
            -- TODO: raise an infrastructure alert if error logging itself fails.
            SET @ErrNumber = ERROR_NUMBER();
        END CATCH;
    END CATCH;
    --------------------------------------------------------------
    -- Step 6: Build the response envelope and return it
    --------------------------------------------------------------
    SET @ResponseJson =
    (
        SELECT CAST(CASE WHEN @StatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS [success],
               @StatusCode                                                              AS [statusCode],
               @Message                                                                 AS [message],
               JSON_QUERY(@DataJson)                                                    AS [data],
               @ReferenceId                                                             AS [referenceId],
               CONVERT(VARCHAR(33), SYSUTCDATETIME(), 127) + 'Z'                        AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS ResponseJson;
END
GO
