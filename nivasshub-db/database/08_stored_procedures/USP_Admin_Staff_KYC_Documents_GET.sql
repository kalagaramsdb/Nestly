/****** Object:  StoredProcedure [dbo].[USP_Admin_Staff_KYC_Documents_GET]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  2026-11-01
-- Description:  Returns the staff KYC documents that need admin attention
--               (Pending, In-Progress or Rejected) for the logged-in admin.
--
--               Processing steps:
--                 1. Validate and trim the input parameters.
--                 2. Validate the admin session (fn_ValidateAdminSession).
--                 3. Authorize the admin role (Niv_Role_Permissions).
--                 4. Resolve the society of the admin.
--                    - Super admin (21) : all societies.
--                    - Any other admin  : only the society mapped to the admin.
--                 5. Fetch the KYC documents (FN_AdminGetStaffKYCDocument).
--                 6. On success (HTTP 200) write an audit entry to
--                    Niv_Admin_Audit_Logs inside a transaction.
--                 7. On any unexpected error roll back, write an entry to
--                    Niv_Error_Log and return HTTP 500 with a trace id.
--                    Internal error details are NEVER returned to the caller.
--
-- Parameters:   @session_token VARCHAR(512) - Admin session token (mandatory).
--               @ipadd         VARCHAR(100) - Client IP address (mandatory).
--               @dinfo         VARCHAR(100) - Client device / user agent (mandatory).
--
-- HTTP codes:   200 - OK (an empty list is a valid result).
--               400 - Bad Request, a mandatory parameter is missing.
--               401 - Unauthorized, session is invalid or expired.
--               403 - Forbidden, no permission or admin not mapped to a society.
--               500 - Internal Server Error, see meta.traceId for support.
--
-- Returns:      One row, one column (response) holding a JSON object:
--               {
--                 "success"    : true | false,
--                 "statusCode" : 200 | 400 | 401 | 403 | 500,
--                 "message"    : "<human readable message>",
--                 "data"       : { "totalRecords": n, "documents": [ ... ] } | null,
--                 "error"      : null | { "code": "...", "description": "..." },
--                 "meta"       : { "timestamp": "yyyy-MM-ddTHH:mm:ss", "traceId": "<guid>" }
--               }
--
-- Tables used:  Niv_Role_Permissions, Niv_Admin_Users (read)
--               Niv_Admin_Audit_Logs (insert on HTTP 200)
--               Niv_Error_Log (insert on exception)
--
-- Dependencies: dbo.fn_ValidateAdminSession, dbo.FN_AdminGetStaffKYCDocument
--
-- Example:      EXEC dbo.USP_Admin_Staff_KYC_Documents_GET
--                    @session_token = 'abc123',
--                    @ipadd         = '10.0.0.5',
--                    @dinfo         = 'Chrome/Windows';
--
-- Change log
-- ---------------------------------------------------------------------------
-- Date         Author            Description
-- ---------------------------------------------------------------------------
-- 2026-11-01   Venkata Ramana    Initial version.
-- 2026-11-01   Venkata Ramana    Added TRY...CATCH, transaction, audit log,
--                                error log, standard HTTP codes.
-- 2026-11-01   Venkata Ramana    Response changed to standard envelope
--                                (success, statusCode, message, data, error,
--                                meta); traceId now returned in meta for
--                                every response.
-- ---------------------------------------------------------------------------
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Admin_Staff_KYC_Documents_GET]
    @session_token VARCHAR(512),
    @ipadd         VARCHAR(100),
    @dinfo         VARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    ------------------------------------------------------------------
    -- Constants
    ------------------------------------------------------------------
    DECLARE @SuperAdminId   BIGINT           = 21;
    DECLARE @PassPhrase     VARCHAR(100)     = 'KTS';              -- TODO: move to secure storage
    DECLARE @ModuleName     VARCHAR(100)     = 'Staff KYC Documents';
    DECLARE @EntityType     VARCHAR(50)      = 'KYC_DOCUMENT';
    DECLARE @AuditAction    VARCHAR(50)      = 'VIEW';
    ------------------------------------------------------------------
    -- Response variables
    ------------------------------------------------------------------
    DECLARE @StatusCode     INT              = 200;
    DECLARE @Message        NVARCHAR(500)    = N'Success';
    DECLARE @TraceId        UNIQUEIDENTIFIER = NEWID();            -- Returned in meta for every call
    DECLARE @TotalRecords   INT              = 0;
    DECLARE @Documents      NVARCHAR(MAX)    = NULL;               -- KYC documents array
    DECLARE @DataJson       NVARCHAR(MAX)    = NULL;               -- "data" object
    DECLARE @ErrorJson      NVARCHAR(MAX)    = NULL;               -- "error" object
    DECLARE @MetaJson       NVARCHAR(MAX)    = NULL;               -- "meta" object
    DECLARE @Response       NVARCHAR(MAX)    = NULL;
    ------------------------------------------------------------------
    -- Working variables
    ------------------------------------------------------------------
    DECLARE @AdminId        BIGINT           = NULL;
    DECLARE @SocietyId      BIGINT           = NULL;
    DECLARE @RoleId         BIGINT           = NULL;
    DECLARE @CurrentDate    DATETIME         = GETDATE();
    DECLARE @FnErrorCode    INT              = NULL;
    DECLARE @FnErrorMsg     VARCHAR(500)     = NULL;
    DECLARE @RowCount       INT              = 0;
    DECLARE @KycJson        NVARCHAR(MAX)    = NULL;
    DECLARE @KycStatusCode  INT              = NULL;
    DECLARE @AuditJson      NVARCHAR(MAX)    = NULL;
    ------------------------------------------------------------------
    -- Error details (logged only, never returned)
    ------------------------------------------------------------------
    DECLARE @ErrNumber      INT              = NULL;
    DECLARE @ErrMessage     NVARCHAR(4000)   = NULL;
    DECLARE @ErrLine        INT              = NULL;
    ------------------------------------------------------------------
    -- Permissions that allow viewing the screen (role needs ANY ONE)
    ------------------------------------------------------------------
    DECLARE @RequiredPermission TABLE
    (
        permission_id BIGINT NOT NULL PRIMARY KEY
    );
    INSERT INTO @RequiredPermission (permission_id)
    VALUES (3), (23), (43), (63);
    BEGIN TRY
        --------------------------------------------------------------
        -- Step 1: Input validation
        --------------------------------------------------------------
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
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Device information is required.';
        END
        --------------------------------------------------------------
        -- Step 2: Session validation
        --------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @AdminId     = v.AdminUserId,
                   @RoleId      = v.RoleId,
                   @FnErrorCode = v.ErrorCode,
                   @FnErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDate) AS v;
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
        END
        --------------------------------------------------------------
        -- Step 3: Authorization
        --------------------------------------------------------------
        IF @StatusCode = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Role_Permissions AS rp
                                  INNER JOIN @RequiredPermission AS rq
                                          ON rq.permission_id = rp.permission_id
                           WHERE  rp.role_id = @RoleId)
        BEGIN
            SET @StatusCode = 403;
            SET @Message    = N'You are not allowed to perform this operation.';
        END
        --------------------------------------------------------------
        -- Step 4: Resolve the society (super admin sees all societies)
        --------------------------------------------------------------
        IF @StatusCode = 200 AND @AdminId <> @SuperAdminId
        BEGIN
            SELECT @SocietyId = au.society_id
            FROM   dbo.Niv_Admin_Users AS au
            WHERE  au.admin_user_id = @AdminId
              AND  au.is_active     = 'A';
            IF @SocietyId IS NULL
            BEGIN
                SET @StatusCode = 403;
                SET @Message    = N'Admin is not mapped to any society.';
            END
        END
        --------------------------------------------------------------
        -- Step 5: Fetch the KYC documents
        --------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SET @KycJson = dbo.FN_AdminGetStaffKYCDocument();
            IF @KycJson IS NULL OR ISJSON(@KycJson) = 0
            BEGIN
                THROW 50001, N'KYC documents data is malformed.', 1;
            END
            SET @KycStatusCode = TRY_CAST(JSON_VALUE(@KycJson, '$.statusCode') AS INT);
            IF @KycStatusCode IS NULL
            BEGIN
                THROW 50002, N'KYC documents response has no status code.', 1;
            END
            IF @KycStatusCode <> 200
            BEGIN
                SET @StatusCode = @KycStatusCode;
                SET @Message    = ISNULL(JSON_VALUE(@KycJson, '$.message'), N'Unable to fetch KYC documents.');
            END
            ELSE
            BEGIN
                SET @Documents    = JSON_QUERY(@KycJson, '$.data');
                SET @TotalRecords = ISNULL(TRY_CAST(JSON_VALUE(@KycJson, '$.totalRecords') AS INT), 0);
                SET @Message      = CASE
                                        WHEN @TotalRecords = 0 THEN N'No KYC documents found.'
                                        ELSE N'KYC documents fetched successfully.'
                                    END;
            END
        END
        --------------------------------------------------------------
        -- Step 6: Audit log (only on HTTP 200)
        --------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SET @AuditJson =
            (
                SELECT @TotalRecords AS [totalRecords],
                       CASE
                           WHEN @AdminId = @SuperAdminId THEN 'ALL_SOCIETIES'
                           ELSE 'SINGLE_SOCIETY'
                       END           AS [scope]
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            );
            BEGIN TRANSACTION;
                INSERT INTO dbo.Niv_Admin_Audit_Logs
                (
                    admin_user_id, society_id, action, module_name, entity_type,
                    entity_id, old_value_json, new_value_json,
                    ip_address, user_agent, created_at
                )
                VALUES
                (
                    @AdminId,
                    @SocietyId,
                    @AuditAction,
                    @ModuleName,
                    @EntityType,
                    NULL,
                    NULL,
                    @AuditJson,
                    LEFT(@ipadd, 45),
                    @dinfo,
                    @CurrentDate
                );
            COMMIT TRANSACTION;
        END
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0
        BEGIN
            ROLLBACK TRANSACTION;
        END
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        SET @StatusCode   = 500;
        SET @Message      = N'An unexpected error occurred. Please contact support with the trace id.';
        SET @Documents    = NULL;
        SET @TotalRecords = 0;
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
            (
                trace_id, procedure_name, error_number,
                error_message, error_line, created_on
            )
            VALUES
            (
                @TraceId,                                   -- Same id the caller receives in meta.traceId
                OBJECT_SCHEMA_NAME(@@PROCID) + N'.' + OBJECT_NAME(@@PROCID),
                @ErrNumber,
                @ErrMessage,
                @ErrLine,
                GETDATE()
            );
        END TRY
        BEGIN CATCH
            DECLARE @LoggingFailed BIT = 1;                 -- Intentionally ignored
        END CATCH
    END CATCH
    ------------------------------------------------------------------
    -- Step 7: Build and return the response envelope
    ------------------------------------------------------------------
    -- "data": object on success, NULL on error
    IF @StatusCode = 200
    BEGIN
        SET @DataJson =
        (
            SELECT @TotalRecords                        AS [totalRecords],
                   JSON_QUERY(ISNULL(@Documents, N'[]')) AS [documents]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );
    END
    -- "error": NULL on success, { code, description } on failure
    IF @StatusCode <> 200
    BEGIN
        SET @ErrorJson =
        (
            SELECT CASE @StatusCode
                       WHEN 400 THEN 'BAD_REQUEST'
                       WHEN 401 THEN 'UNAUTHORIZED'
                       WHEN 403 THEN 'FORBIDDEN'
                       WHEN 500 THEN 'INTERNAL_SERVER_ERROR'
                       ELSE 'REQUEST_FAILED'
                   END       AS [code],
                   @Message  AS [description]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );
    END
    -- "meta": timestamp + traceId
    SET @MetaJson =
    (
        SELECT CONVERT(VARCHAR(19), GETDATE(), 126) AS [timestamp],   -- yyyy-MM-ddTHH:mm:ss
               CONVERT(VARCHAR(36), @TraceId)       AS [traceId]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    SET @Response =
    (
        SELECT
            CAST(CASE WHEN @StatusCode = 200 THEN 1 ELSE 0 END AS BIT) AS [success],
            @StatusCode                                                AS [statusCode],
            @Message                                                   AS [message],
            JSON_QUERY(@DataJson)                                      AS [data],
            JSON_QUERY(@ErrorJson)                                     AS [error],
            JSON_QUERY(@MetaJson)                                      AS [meta]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @Response AS [response];
END
GO
