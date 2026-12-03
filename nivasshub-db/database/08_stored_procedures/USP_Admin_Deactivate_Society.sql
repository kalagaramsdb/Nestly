/****** Object:  StoredProcedure [dbo].[USP_Admin_Deactivate_Society]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 17-Nov-2026
-- Modified:    
-- Modified:    
-- Description: Deactivates a society (Niv_Society_Registrations.isactive 'A' -> 'N').
--              Flow:
--                1. Validate and trim input parameters            -> 400
--                2. Validate the admin session                    -> 401
--                3. Authorize the admin's role (any of 93-96)     -> 403
--                4. Lock and read the society (inside a tran)     -> 404 / 409
--                5. Update the society status                     -> 409 if no row changed
--                6. Write an audit row (Niv_Admin_Audit_Logs)     -> on success only
--                7. COMMIT, then return the JSON response         -> 200
--              Any unexpected error: ROLLBACK, log the error in Niv_Error_Log
--              and return 500 with a support reference id (trace_id).
--
-- Returns:     Single-row, single-column result set named [Response] holding a JSON envelope.
--
--              Success (200):
--              {
--                "status": "success",
--                "statusCode": 200,
--                "message": "Society deactivated successfully.",
--                "data": { "societyId": 25, "status": "INACTIVE", "deactivatedOn": "2026-11-17T10:15:30.000" },
--                "timestamp": "2026-11-17T10:15:30.000"
--              }
--
--              Failure (4xx / 5xx):
--              {
--                "status": "error",
--                "statusCode": 404,
--                "message": "Society not found.",
--                "error": { "code": "NOT_FOUND", "referenceId": "<guid, 500 only>" },
--                "timestamp": "2026-11-17T10:15:30.000"
--              }
--
--              HTTP status codes used:
--                200 OK                    Society deactivated
--                400 Bad Request           Missing / invalid input
--                401 Unauthorized          Missing, invalid or expired session
--                403 Forbidden             Role lacks the required permission
--                404 Not Found             Society does not exist
--                409 Conflict              Society already inactive / state changed concurrently
--                500 Internal Server Error Unexpected failure (see Niv_Error_Log.trace_id)
--
-- Change log:
--   17-Nov-2026  Venkata Ramana  Rewritten. Fixes and changes:
--     B1  Removed the leftover template line "SELECT <@Param1, sysname, @p1>..." (syntax error).
--     B2  Added TRY/CATCH with BEGIN TRAN / COMMIT / ROLLBACK (SET XACT_ABORT ON).
--     B3  Society read used NOLOCK (dirty read, race with the update). Now read with
--         UPDLOCK, HOLDLOCK inside the transaction.
--     B4  UPDATE never checked the affected row count, so "success" was returned even if
--         nothing changed. @@ROWCOUNT is now captured and checked.
--     B5  Wrong status codes: "not found" used 403 (now 404); "already inactive" used 403 (now 409).
--     B6  The audit entry was never written. Now written on success (Niv_Admin_Audit_Logs).
--     B7  Errors were never logged. Now logged in Niv_Error_Log (after ROLLBACK so the row survives).
--     B8  No response was returned. Now returns a standard JSON envelope.
--     B9  Stale KYC variables/comments (@ApproverName, @DocStatus, KYC_APPROVED ...) copied from
--         another procedure were removed.
--     B10 updated_on used GETDATE() separately; now uses the single @CurrentDate captured per call.
--     B11 @ipadd length validated against Niv_Admin_Audit_Logs.ip_address (VARCHAR(45)).
--     B12 Procedure name corrected: Deactivating -> Deactivate. Update callers.
--     B13 CREATE PROCEDURE -> CREATE OR ALTER PROCEDURE with the dbo schema.
--     B14 Raw error text is never returned to the caller (information leak).
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Admin_Deactivate_Society]
    @session_token  VARCHAR(MAX),       -- Admin session token
    @socid          BIGINT,             -- Society to deactivate (Niv_Society_Registrations.soc_id)
    @ipadd          VARCHAR(100),       -- Caller IP address (max 45 chars once trimmed)
    @dinfo          VARCHAR(100)        -- Caller device / user-agent information
AS
BEGIN
    -- NOCOUNT: stops "rows affected" messages from interfering with the result set.
    -- XACT_ABORT: any run-time error rolls the transaction back automatically.
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    ----------------------------------------------------------------------
    -- Response variables
    ----------------------------------------------------------------------
    DECLARE @StatusCode     INT              = 200;                -- HTTP status code of the response
    DECLARE @Message        NVARCHAR(500)    = N'Success';         -- Message shown to the caller
    DECLARE @ReferenceId    UNIQUEIDENTIFIER = NULL;               -- Support reference (500 only) = Niv_Error_Log.trace_id
    DECLARE @DataJson       NVARCHAR(MAX)    = NULL;               -- "data" node of the response
    DECLARE @ErrorJson      NVARCHAR(MAX)    = NULL;               -- "error" node of the response
    DECLARE @ResponseJson   NVARCHAR(MAX)    = NULL;               -- Final response envelope
    ----------------------------------------------------------------------
    -- Session validation variables
    ----------------------------------------------------------------------
    DECLARE @PassPhrase     VARCHAR(100)     = 'KTS';              -- TODO: move to secure storage (never hard-code secrets)
    DECLARE @CurrentDate    DATETIME         = GETDATE();          -- Computed once: GETDATE() is not allowed inside
                                                                   -- fn_ValidateAdminSession, and it keeps every
                                                                   -- timestamp written by this call identical
    DECLARE @AdminId        BIGINT           = NULL;               -- Admin user that owns the session
    DECLARE @RoleId         BIGINT           = NULL;               -- Role of the session owner (used for authorization)
    DECLARE @FnErrorCode    INT              = NULL;               -- Status returned by the session function
    DECLARE @FnErrorMsg     VARCHAR(500)     = NULL;               -- Message returned by the session function
    DECLARE @RowCount       INT              = 0;                  -- Row count captured after DML / function calls
    ----------------------------------------------------------------------
    -- Society details (as currently stored in the database)
    ----------------------------------------------------------------------
    DECLARE @SocietyFound   BIT              = 0;                  -- 1 when the society row exists
    DECLARE @SocietyStatus  VARCHAR(10)      = NULL;               -- Current isactive value: A (active) / N (inactive)
    DECLARE @OldUpdatedOn   DATETIME         = NULL;               -- updated_on before the change (audit)
    ----------------------------------------------------------------------
    -- Audit trail variables (written to Niv_Admin_Audit_Logs on success)
    ----------------------------------------------------------------------
    DECLARE @AuditAction    VARCHAR(50)      = 'SOCIETY_DEACTIVATED';
    DECLARE @OldValueJson   NVARCHAR(MAX)    = NULL;               -- State of the society before the change
    DECLARE @NewValueJson   NVARCHAR(MAX)    = NULL;               -- State of the society after the change
    ----------------------------------------------------------------------
    -- Error details (captured in CATCH, for logging only - never returned to the caller)
    ----------------------------------------------------------------------
    DECLARE @ErrNumber      INT              = NULL;
    DECLARE @ErrMessage     NVARCHAR(4000)   = NULL;
    DECLARE @ErrLine        INT              = NULL;
    DECLARE @ErrProcedure   NVARCHAR(256)    = NULL;
    ----------------------------------------------------------------------
    -- Permissions that allow this operation (ANY of these is sufficient).
    -- NOTE: these ids are the "Register Guard" screen permissions carried over
    --       from the original code. Confirm that "view" permissions are really
    --       the intended gate for a deactivate action.
    ----------------------------------------------------------------------
    DECLARE @RequiredPermission TABLE
    (
        permission_id BIGINT NOT NULL PRIMARY KEY
    );
    INSERT INTO @RequiredPermission (permission_id)
    VALUES (93), (94), (95), (96);
    BEGIN TRY
        ------------------------------------------------------------------
        -- Step 1: Normalize and validate input parameters (-> 400)
        ------------------------------------------------------------------
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        SET @socid         = ISNULL(@socid, 0);
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Session token is required.';
        END
        ELSE IF @socid = 0
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Society details are required.';
        END
        ELSE IF @socid = 1
        BEGIN
            -- Society id 1 is protected and can never be deactivated (rule carried over from the original code).
            SET @StatusCode = 400;
            SET @Message    = N'Invalid action.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'IP address is required.';
        END
        ELSE IF LEN(@ipadd) > 45
        BEGIN
            -- Niv_Admin_Audit_Logs.ip_address is VARCHAR(45)
            SET @StatusCode = 400;
            SET @Message    = N'IP address is invalid.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Device information is required.';
        END
        ------------------------------------------------------------------
        -- Step 2: Validate the admin session (-> 401 or the function's own code)
        ------------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @AdminId     = v.AdminUserId,
                   @RoleId      = v.RoleId,
                   @FnErrorCode = v.ErrorCode,
                   @FnErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDate) AS v;
            SET @RowCount = @@ROWCOUNT;     -- Capture immediately; the next statement would reset it
            IF @RowCount = 0 OR @FnErrorCode IS NULL
            BEGIN
                -- Function returned nothing: treat as an invalid session
                SET @StatusCode = 401;
                SET @Message    = N'Invalid or expired session.';
            END
            ELSE IF @FnErrorCode <> 200
            BEGIN
                -- Pass through the function's verdict (e.g. 401 expired)
                SET @StatusCode = @FnErrorCode;
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
            END
        END
        ------------------------------------------------------------------
        -- Step 3: Authorization (role must hold at least one permission -> 403)
        ------------------------------------------------------------------
        IF @StatusCode = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Role_Permissions AS rp      -- No NOLOCK: authorization needs committed data
                                  INNER JOIN @RequiredPermission AS rq
                                          ON rq.permission_id = rp.permission_id
                           WHERE  rp.role_id = @RoleId)
        BEGIN
            SET @StatusCode = 403;
            SET @Message    = N'You are not allowed to perform this operation.';
        END
        ------------------------------------------------------------------
        -- Steps 4-6: Read, update and audit in ONE transaction
        ------------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            BEGIN TRANSACTION;
            -- Step 4: Lock and read the society.
            -- UPDLOCK + HOLDLOCK keep other sessions from changing the row between this
            -- read and the update below (replaces the original NOLOCK dirty read).
            SELECT @SocietyFound  = 1,
                   @SocietyStatus = sr.isactive,
                   @OldUpdatedOn  = sr.updated_on
            FROM   dbo.Niv_Society_Registrations AS sr WITH (UPDLOCK, HOLDLOCK)
            WHERE  sr.soc_id = @socid;
            IF @SocietyFound = 0
            BEGIN
                SET @StatusCode = 404;
                SET @Message    = N'Society not found.';
            END
            ELSE IF @SocietyStatus = 'N'
            BEGIN
                SET @StatusCode = 409;
                SET @Message    = N'Society is already in inactive state.';
            END
            ELSE IF @SocietyStatus <> 'A'
            BEGIN
                SET @StatusCode = 409;
                SET @Message    = N'Society is not in a state that can be deactivated.';
            END
            IF @StatusCode = 200
            BEGIN
                -- Snapshot before the change (audit)
                SET @OldValueJson = (SELECT @socid         AS society_id,
                                            @SocietyStatus AS isactive,
                                            @OldUpdatedOn  AS updated_on
                                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
                -- Step 5: Deactivate
                UPDATE dbo.Niv_Society_Registrations WITH (ROWLOCK)
                SET    isactive   = 'N',
                       updated_on = @CurrentDate
                WHERE  soc_id   = @socid
                  AND  isactive = 'A';
                SET @RowCount = @@ROWCOUNT;     -- Capture immediately
                IF @RowCount = 0
                BEGIN
                    -- Row changed after it was read: do not report success
                    SET @StatusCode = 409;
                    SET @Message    = N'Society status changed. Please refresh and try again.';
                END
            END
            IF @StatusCode = 200
            BEGIN
                -- Snapshot after the change (audit)
                SET @NewValueJson = (SELECT @socid       AS society_id,
                                            'N'          AS isactive,
                                            @CurrentDate AS updated_on
                                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
                -- Step 6: Audit trail (admin_audit_log_id is an identity column - not inserted)
                INSERT INTO dbo.Niv_Admin_Audit_Logs
                       (admin_user_id, society_id, action, module_name, entity_type, entity_id,
                        old_value_json, new_value_json, ip_address, user_agent, created_at)
                VALUES (@AdminId, @socid, @AuditAction, 'Society Management', 'SOCIETY', @socid,
                        @OldValueJson, @NewValueJson, @ipadd, @dinfo, @CurrentDate);
                COMMIT TRANSACTION;
                SET @Message  = N'Society deactivated successfully.';
                SET @DataJson = (SELECT (select CONVERT(varchar(max), DECRYPTBYPASSPHRASE(@PassPhrase, society_name)) from Niv_Society_Registrations with (nolock) where soc_id = @socid)                                   AS SocietyName,
                                        'INACTIVE'                              AS [status],
                                        CONVERT(VARCHAR(33), @CurrentDate, 126) AS deactivatedOn
                                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
            END
            ELSE
            BEGIN
                -- Business-rule failure: nothing was changed, release the locks
                ROLLBACK TRANSACTION;
            END
        END
    END TRY
    BEGIN CATCH
        -- Capture the error details first (before anything else resets them)
        SET @ErrNumber    = ERROR_NUMBER();
        SET @ErrMessage   = ERROR_MESSAGE();
        SET @ErrLine      = ERROR_LINE();
        SET @ErrProcedure = ERROR_PROCEDURE();
        -- Roll back before logging, otherwise the log row would be rolled back too
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @StatusCode  = 500;
        SET @Message     = N'An unexpected error occurred. Please contact support with the reference id.';
        SET @ReferenceId = NEWID();
        SET @DataJson    = NULL;
        -- Logging must never break the response, so it has its own TRY/CATCH
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@ReferenceId, ISNULL(@ErrProcedure, OBJECT_NAME(@@PROCID)),
                    @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Intentionally ignored: the caller still gets a 500 with a reference id
        END CATCH
    END CATCH
    ----------------------------------------------------------------------
    -- Build the JSON response (single exit point)
    ----------------------------------------------------------------------
    IF @StatusCode <> 200
    BEGIN
        SET @ErrorJson = (SELECT CASE @StatusCode
                                     WHEN 400 THEN 'BAD_REQUEST'
                                     WHEN 401 THEN 'UNAUTHORIZED'
                                     WHEN 403 THEN 'FORBIDDEN'
                                     WHEN 404 THEN 'NOT_FOUND'
                                     WHEN 409 THEN 'CONFLICT'
                                     WHEN 500 THEN 'INTERNAL_SERVER_ERROR'
                                     ELSE 'ERROR'
                                 END         AS code,
                                 @ReferenceId AS referenceId      -- NULL (omitted) unless 500
                          FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
    END
    SET @ResponseJson = (SELECT CASE WHEN @StatusCode = 200 THEN 'success' ELSE 'error' END AS [status],
                                @StatusCode                                                  AS statusCode,
                                @Message                                                     AS [message],
                                JSON_QUERY(@DataJson)                                        AS [data],
                                JSON_QUERY(@ErrorJson)                                       AS [error],
                                CONVERT(VARCHAR(33), GETDATE(), 126)                         AS [timestamp]
                         FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
    SELECT @ResponseJson AS Response;
END
GO
