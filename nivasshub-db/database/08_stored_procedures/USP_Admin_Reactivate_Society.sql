/****** Object:  StoredProcedure [dbo].[USP_Admin_Reactivate_Society]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
 
-- =============================================
-- Author:      Harika Manya
-- Created:     Venkata Ramana
-- Create date: 19-Nov-2026
-- Modified:    Venkata Ramana - 19-Nov-2026 - Normalized
-- Modified:    <Name> - <dd-MMM-yyyy> - <Short reason>
-- Description: Reactivates an inactive society (isactive: 'N' -> 'A').
--              Flow:
--                1. Validate input parameters
--                2. Validate admin session
--                3. Authorize the admin role (permission check)
--                4. Read and lock the society row
--                5. Update the society status to Active
--                6. Write an audit log entry
--                7. Commit and return a JSON response
--              Any unexpected error is rolled back, logged to
--              dbo.Niv_Error_Log and returned with a referenceId.
--
-- Parameters:  @session_token - Admin session token (required)
--              @socid         - Society id to reactivate (required, > 1)
--              @ipadd         - Client IP address (required, max 45 chars)
--              @dinfo         - Client device / user agent (required)
--
-- Returns:     Single-row, single-column result set [Response] (JSON):
--              {
--                "success"    : true | false,
--                "statusCode" : 200 | 400 | 401 | 403 | 404 | 409 | 500,
--                "message"    : "Human readable message",
--                "data"       : { societyId, societyName, status, reactivatedOn } | null,
--                "error"      : { code, referenceId } | null,
--                "meta"       : { timestamp }   -- ISO 8601, UTC
--              }
--
-- HTTP status codes used:
--              200 OK                    - Society reactivated
--              400 Bad Request           - Missing / invalid input
--              401 Unauthorized          - Invalid or expired session
--              403 Forbidden             - No permission / protected society
--              404 Not Found             - Society does not exist
--              409 Conflict              - Society is not in a reactivatable state
--              500 Internal Server Error - Unexpected failure (see referenceId)
--
-- Tables:      dbo.Niv_Society_Registrations (read / update)
--              dbo.Niv_Role_Permissions      (read)
--              dbo.Niv_Admin_Audit_Logs      (insert on success)
--              dbo.Niv_Error_Log             (insert on unexpected error)
--
-- Change log
-- ---------------------------------------------------------------------
-- Version | Date        | Author         | Description
-- ---------------------------------------------------------------------
-- 1.0     | 19-Nov-2026 | Venkata Ramana | Initial version
-- 1.1     | 19-Nov-2026 | Venkata Ramana | Review fixes: invalid multi-row
--         |             |                | VALUES syntax, NULL status
--         |             |                | handling, response built inside
--         |             |                | transaction, standard JSON
--         |             |                | envelope, redundant audit JSON
--         |             |                | attributes removed, comments added
-- ---------------------------------------------------------------------
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Admin_Reactivate_Society]
    @session_token VARCHAR(MAX),
    @socid         BIGINT,
    @ipadd         VARCHAR(100),
    @dinfo         VARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;  -- Any run-time error dooms the transaction and rolls it back
 
    ----------------------------------------------------------------------
    -- Response variables
    ----------------------------------------------------------------------
    DECLARE @StatusCode   INT              = 200;
    DECLARE @Message      NVARCHAR(500)    = N'Society reactivated successfully.';
    DECLARE @ReferenceId  UNIQUEIDENTIFIER = NULL;   -- Only set for 500 errors
    DECLARE @DataJson     NVARCHAR(MAX)    = NULL;
    DECLARE @ErrorJson    NVARCHAR(MAX)    = NULL;
    DECLARE @ResponseJson NVARCHAR(MAX)    = NULL;
 
    ----------------------------------------------------------------------
    -- Session validation variables
    ----------------------------------------------------------------------
    -- NOTE: Pass phrase is hard-coded for backward compatibility.
    --       Move it to a secured store (certificate / symmetric key /
    --       secrets vault) as soon as possible.
    DECLARE @PassPhrase  VARCHAR(100) = 'KTS';
    DECLARE @CurrentDate DATETIME     = GETDATE();        -- Matches existing column convention
    DECLARE @UtcNow      DATETIME2(3) = SYSUTCDATETIME(); -- Used only in the API response
    DECLARE @AdminId     BIGINT       = NULL;
    DECLARE @RoleId      BIGINT       = NULL;
    DECLARE @FnErrorCode INT          = NULL;
    DECLARE @FnErrorMsg  VARCHAR(500) = NULL;
    DECLARE @RowCount    INT          = 0;
 
    ----------------------------------------------------------------------
    -- Society variables
    ----------------------------------------------------------------------
    DECLARE @SocietyFound  BIT           = 0;
    DECLARE @SocietyStatus VARCHAR(10)   = NULL;
    DECLARE @OldUpdatedOn  DATETIME      = NULL;
    DECLARE @SocietyName   NVARCHAR(500) = NULL;
 
    ----------------------------------------------------------------------
    -- Audit variables
    ----------------------------------------------------------------------
    DECLARE @AuditAction  VARCHAR(50)   = 'SOCIETY_REACTIVATED';
    DECLARE @OldValueJson NVARCHAR(MAX) = NULL;
    DECLARE @NewValueJson NVARCHAR(MAX) = NULL;
 
    ----------------------------------------------------------------------
    -- Error variables
    ----------------------------------------------------------------------
    DECLARE @ErrNumber    INT            = NULL;
    DECLARE @ErrMessage   NVARCHAR(4000) = NULL;
    DECLARE @ErrLine      INT            = NULL;
    DECLARE @ErrProcedure NVARCHAR(256)  = NULL;
 
    ----------------------------------------------------------------------
    -- Required permissions (any one of them is sufficient)
    -- Permission ids 97, 98, 99, 100 are checked directly in Step 3.
    -- (The original table variable was removed: it only held 4 constants
    --  and its multi-row INSERT used invalid VALUES syntax.)
    ----------------------------------------------------------------------
 
    BEGIN TRY
 
        ------------------------------------------------------------------
        -- Step 1: Validate input parameters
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
        ELSE IF @socid <= 0
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'A valid society id is required.';
        END
        ELSE IF @socid = 1
        BEGIN
            -- Society id 1 is treated as a protected / system record.
            SET @StatusCode = 403;
            SET @Message    = N'This society cannot be reactivated.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'IP address is required.';
        END
        ELSE IF LEN(@ipadd) > 45   -- Audit column ip_address is VARCHAR(45)
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'IP address is invalid.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Device information is required.';
        END
 
        ------------------------------------------------------------------
        -- Step 2: Validate admin session
        ------------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                @AdminId     = v.AdminUserId,
                @RoleId      = v.RoleId,
                @FnErrorCode = v.ErrorCode,
                @FnErrorMsg  = v.ErrorMsg
            FROM dbo.fn_ValidateAdminSession
                 (
                     @session_token,
                     @PassPhrase,
                     @CurrentDate
                 ) AS v;
 
            SET @RowCount = @@ROWCOUNT;
 
            IF @RowCount = 0 OR @FnErrorCode IS NULL
            BEGIN
                SET @StatusCode = 401;
                SET @Message    = N'Invalid or expired session.';
            END
            ELSE IF @FnErrorCode <> 200
            BEGIN
                SET @StatusCode = @FnErrorCode;
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
            END
            ELSE IF @AdminId IS NULL OR @RoleId IS NULL
            BEGIN
                -- Defensive check: a "valid" session must identify the admin and role.
                SET @StatusCode = 401;
                SET @Message    = N'Invalid or expired session.';
            END
        END
 
        ------------------------------------------------------------------
        -- Step 3: Authorization
        -- The admin's role must hold at least one of the required permissions.
        ------------------------------------------------------------------
        IF @StatusCode = 200
           AND NOT EXISTS
               (
                   SELECT 1
                   FROM dbo.Niv_Role_Permissions AS rp
                   WHERE rp.role_id = @RoleId
                     AND rp.permission_id IN (97, 98, 99, 100)
               )
        BEGIN
            SET @StatusCode = 403;
            SET @Message    = N'You are not allowed to perform this operation.';
        END
 
        ------------------------------------------------------------------
        -- Steps 4-6: Read, reactivate and audit in ONE transaction
        ------------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            BEGIN TRANSACTION;
 
            --------------------------------------------------------------
            -- Step 4: Read and lock the society row
            -- UPDLOCK + HOLDLOCK prevents another session from changing
            -- the status between this read and the update below.
            --------------------------------------------------------------
            SELECT
                @SocietyFound  = 1,
                @SocietyStatus = sr.isactive,
                @OldUpdatedOn  = sr.updated_on,
                @SocietyName   = CONVERT(NVARCHAR(500),
                                         DECRYPTBYPASSPHRASE(@PassPhrase, sr.society_name))
            FROM dbo.Niv_Society_Registrations AS sr WITH (UPDLOCK, HOLDLOCK)
            WHERE sr.soc_id = @socid;
 
            IF @SocietyFound = 0
            BEGIN
                SET @StatusCode = 404;
                SET @Message    = N'Society not found.';
            END
            ELSE IF @SocietyStatus = 'A'
            BEGIN
                SET @StatusCode = 409;
                SET @Message    = N'Society is already active.';
            END
            ELSE IF ISNULL(@SocietyStatus, '') <> 'N'   -- ISNULL: NULL <> 'N' is UNKNOWN, not TRUE
            BEGIN
                SET @StatusCode = 409;
                SET @Message    = N'Society is not in a state that can be reactivated.';
            END
 
            --------------------------------------------------------------
            -- Step 5: Reactivate the society (N -> A)
            --------------------------------------------------------------
            IF @StatusCode = 200
            BEGIN
                -- Old value snapshot for audit.
                -- Only the changed attributes are stored; society_id is
                -- already held in the audit columns society_id / entity_id.
                SET @OldValueJson =
                (
                    SELECT
                        @SocietyStatus AS isactive,
                        @OldUpdatedOn  AS updated_on
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                );
 
                UPDATE dbo.Niv_Society_Registrations
                SET isactive   = 'A',
                    updated_on = @CurrentDate
                WHERE soc_id   = @socid
                  AND isactive = 'N';   -- Guard against concurrent status change
 
                SET @RowCount = @@ROWCOUNT;
 
                IF @RowCount = 0
                BEGIN
                    SET @StatusCode = 409;
                    SET @Message    = N'Society status changed. Please refresh and try again.';
                END
            END
 
            --------------------------------------------------------------
            -- Step 6: Audit logging (success path only)
            --------------------------------------------------------------
            IF @StatusCode = 200
            BEGIN
                SET @NewValueJson =
                (
                    SELECT
                        'A'          AS isactive,
                        @CurrentDate AS updated_on
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                );
 
                -- admin_audit_log_id is an identity column: not inserted.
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
                    @socid,
                    @AuditAction,
                    'Society Management',
                    'SOCIETY',
                    @socid,
                    @OldValueJson,
                    @NewValueJson,
                    @ipadd,
                    @dinfo,
                    @CurrentDate
                );
 
                -- Build the response payload BEFORE commit so that a failure
                -- here rolls everything back (no "committed but 500" state).
                SET @DataJson =
                (
                    SELECT
                        --@socid                                  AS societyId,
                        @SocietyName                            AS societyName,
                        'ACTIVE'                                AS [status],
                        CONVERT(VARCHAR(33), @UtcNow, 127)      AS reactivatedOn  -- ISO 8601 UTC
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                );
 
                COMMIT TRANSACTION;
            END
            ELSE
            BEGIN
                -- Not-found / conflict: nothing was changed, release locks.
                ROLLBACK TRANSACTION;
            END
        END
 
    END TRY
    BEGIN CATCH
 
        ------------------------------------------------------------------
        -- Capture error details first (before any other statement runs)
        ------------------------------------------------------------------
        SET @ErrNumber    = ERROR_NUMBER();
        SET @ErrMessage   = ERROR_MESSAGE();
        SET @ErrLine      = ERROR_LINE();
        SET @ErrProcedure = ERROR_PROCEDURE();
 
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
 
        SET @StatusCode  = 500;
        SET @Message     = N'An unexpected error occurred. Please contact support with the reference id.';
        SET @ReferenceId = NEWID();
        SET @DataJson    = NULL;
 
        ------------------------------------------------------------------
        -- Error logging (error_log_id is an identity column: not inserted)
        ------------------------------------------------------------------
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
                @ReferenceId,
                ISNULL(@ErrProcedure, OBJECT_NAME(@@PROCID)),
                @ErrNumber,
                @ErrMessage,
                @ErrLine,
                GETDATE()
            );
        END TRY
        BEGIN CATCH
            -- Never interrupt the API response if error logging itself fails.
        END CATCH
 
    END CATCH
 
    ----------------------------------------------------------------------
    -- Step 7: Build the final JSON response
    ----------------------------------------------------------------------
    IF @StatusCode <> 200
    BEGIN
        SET @DataJson = NULL;
 
        SET @ErrorJson =
        (
            SELECT
                CASE @StatusCode
                    WHEN 400 THEN 'BAD_REQUEST'
                    WHEN 401 THEN 'UNAUTHORIZED'
                    WHEN 403 THEN 'FORBIDDEN'
                    WHEN 404 THEN 'NOT_FOUND'
                    WHEN 409 THEN 'CONFLICT'
                    WHEN 500 THEN 'INTERNAL_SERVER_ERROR'
                    ELSE 'ERROR'
                END          AS code,
                @ReferenceId AS referenceId
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
 
    SET @ResponseJson =
    (
        SELECT
            CASE WHEN @StatusCode = 200 THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS success,
            @StatusCode                         AS statusCode,
            @Message                            AS [message],
            JSON_QUERY(@DataJson)               AS [data],
            JSON_QUERY(@ErrorJson)              AS [error],
            CONVERT(VARCHAR(33), SYSUTCDATETIME(), 127) AS [meta.timestamp]  -- ISO 8601 UTC
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
 
    SELECT @ResponseJson AS Response;
 
END
GO
