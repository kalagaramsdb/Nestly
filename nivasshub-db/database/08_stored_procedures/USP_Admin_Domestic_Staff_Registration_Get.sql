/****** Object:  StoredProcedure [dbo].[USP_Admin_Domestic_Staff_Registration_Get]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  2026-10-31
-- Modified by:  Venkata Ramana
-- Modified on:  2026-10-31
-- Description:  Returns the master data needed by the Admin Domestic Staff
--               Registration screen (staff roles, KYC documents, countries and,
--               for admin 21, societies) after validating the admin session
--               and checking permissions. A successful read is audited in
--               Niv_Admin_Audit_Logs; unexpected errors are logged in
--               Niv_Error_Log.
--
-- Parameters:
--   @session_token  VARCHAR(512)  - Admin session token. Required.
--   @dinfo          VARCHAR(100)  - Device / user-agent information. Required.
--   @ipadd          VARCHAR(100)  - Client IP address (max 45 characters). Required.
--
-- Returns:      Single row, single column [Response] (NVARCHAR(MAX) JSON):
--   {
--     "success"     : true | false,
--     "statusCode"  : 200 | 400 | 401 | 403 | 404 | 500,
--     "message"     : "<text>",
--     "data"        : { staffRoles, kycDocuments, countries, societies* } | null,
--     "error"       : null | { "code": "<ERROR_CODE>", "details": "<text>" },
--     "referenceId" : "<guid>",   -- always returned; on 500 it matches Niv_Error_Log.trace_id
--     "timestamp"   : "<UTC ISO-8601, e.g. 2026-10-31T09:25:47.4556911Z>"
--   }
--   * societies is returned for admin 21 only.
--
-- Usage:
--   EXEC dbo.USP_Admin_Domestic_Staff_Registration_Get
--        @session_token = 'token', @dinfo = 'Chrome/Windows', @ipadd = '127.0.0.1';
--
-- Dependencies:
--   dbo.fn_ValidateAdminSession, dbo.fn_GetStaffRolesAndSocieties_Json,
--   dbo.Niv_Role_Permissions, dbo.Niv_Admin_Audit_Logs, dbo.Niv_Error_Log
--
-- Change log:
--   Date        Author           Description
--   ----------  ---------------  ------------------------------------------------
--   2026-10-31  Venkata Ramana   Initial version (session validation, authorization)
--   2026-10-31  Venkata Ramana   Added TRY...CATCH with Niv_Error_Log logging,
--                                audit logging on success, input length validation,
--                                removed template placeholder SELECT.
--   2026-10-31  Venkata Ramana   Response changed to standard envelope:
--                                success, statusCode, message, data, error,
--                                referenceId, timestamp. Removed meta. referenceId
--                                is now generated for every request. Added error
--                                object with code. Null keys are now emitted
--                                (INCLUDE_NULL_VALUES).
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Admin_Domestic_Staff_Registration_Get]
    @session_token VARCHAR(512),
    @dinfo         VARCHAR(100),
    @ipadd         VARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;
    -- -----------------------------------------
    -- Constants
    -- -----------------------------------------
    DECLARE @ModuleName     VARCHAR(100)     = 'Domestic Staff Registration';
    DECLARE @AuditAction    VARCHAR(50)      = 'VIEW';
    DECLARE @PassPhrase     VARCHAR(100)     = 'KTS';           -- TODO: move to secure storage
    DECLARE @MaxIpLength    INT              = 45;              -- Niv_Admin_Audit_Logs.ip_address length
    -- -----------------------------------------
    -- Working variables
    -- -----------------------------------------
    DECLARE @StatusCode     INT              = 200;             -- HTTP-style status
    DECLARE @Message        NVARCHAR(500)    = N'Data retrieved successfully.';
    DECLARE @ReferenceId    UNIQUEIDENTIFIER = NEWID();         -- Trace id returned on every response
    DECLARE @CurrentDate    DATETIME         = GETDATE();       -- Computed once; GETDATE() is not allowed
                                                                -- inside fn_ValidateAdminSession
    DECLARE @AdminId        BIGINT           = NULL;            -- Admin who owns the session
    DECLARE @RoleId         BIGINT           = NULL;            -- Role of the session owner (authorization)
    DECLARE @FnErrorCode    INT              = NULL;            -- Status returned by the session function
    DECLARE @FnErrorMsg     VARCHAR(500)     = NULL;            -- Message returned by the session function
    DECLARE @MasterDataJson NVARCHAR(MAX)    = NULL;            -- Output of fn_GetStaffRolesAndSocieties_Json
    DECLARE @DataJson       NVARCHAR(MAX)    = NULL;            -- $.data of the function output
    DECLARE @ErrorJson      NVARCHAR(MAX)    = NULL;            -- error object (NULL on success)
    DECLARE @ErrorCode      VARCHAR(50)      = NULL;            -- Machine-readable error code
    DECLARE @Timestamp      VARCHAR(40)      = NULL;            -- UTC ISO-8601 timestamp
    DECLARE @ResponseJson   NVARCHAR(MAX)    = NULL;            -- Final envelope
    -- Error details captured in CATCH
    DECLARE @ErrNumber      INT;
    DECLARE @ErrMessage     NVARCHAR(4000);
    DECLARE @ErrLine        INT;
    DECLARE @ErrProcedure   NVARCHAR(400);
    -- Permissions that allow viewing the Register Guard screen (ANY of these)
    DECLARE @RequiredPermission TABLE (permission_id BIGINT NOT NULL PRIMARY KEY);
    INSERT INTO @RequiredPermission (permission_id)
    VALUES (3), (23), (43), (63);
    BEGIN TRY
        -- -----------------------------------------
        -- Step 1: Sanitize and validate input
        -- -----------------------------------------
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Session token is required.';
        END
        ELSE IF @ipadd = '' OR LEN(@ipadd) > @MaxIpLength
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Process declined!';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Process declined!';
        END
        -- -----------------------------------------
        -- Step 2: Validate the admin session
        -- -----------------------------------------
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
                SET @StatusCode = 401;
                SET @Message    = N'Invalid or expired session.';
            END
        END
        -- -----------------------------------------
        -- Step 3: Authorization (role must hold at least one permission)
        -- -----------------------------------------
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
        -- -----------------------------------------
        -- Step 4: Fetch master data
        -- -----------------------------------------
        IF @StatusCode = 200
        BEGIN
            SET @MasterDataJson = dbo.fn_GetStaffRolesAndSocieties_Json(@AdminId);
            IF @MasterDataJson IS NULL OR LTRIM(RTRIM(@MasterDataJson)) = N''
            BEGIN
                SET @StatusCode = 404;
                SET @Message    = N'Master data not found.';
            END
            ELSE IF ISJSON(@MasterDataJson) = 0
            BEGIN
                SET @StatusCode     = 500;
                SET @Message        = N'Master data is malformed.';
                SET @MasterDataJson = NULL;
            END
            ELSE IF ISNULL(JSON_VALUE(@MasterDataJson, '$.statusCode'), '0') <> '200'
            BEGIN
                -- The function returned its own error envelope
                SET @StatusCode     = ISNULL(TRY_CAST(JSON_VALUE(@MasterDataJson, '$.statusCode') AS INT), 500);
                SET @Message        = ISNULL(JSON_VALUE(@MasterDataJson, '$.message'), N'Unable to retrieve master data.');
                SET @MasterDataJson = NULL;
            END
            ELSE
            BEGIN
                SET @DataJson = JSON_QUERY(@MasterDataJson, '$.data');
            END
        END
        -- -----------------------------------------
        -- Step 5: Audit log (successful requests only)
        -- -----------------------------------------
        IF @StatusCode = 200
        BEGIN
            INSERT INTO dbo.Niv_Admin_Audit_Logs
                   (admin_user_id, society_id, action, module_name, entity_type, entity_id,
                    old_value_json, new_value_json, ip_address, user_agent, created_at)
            VALUES (@AdminId, NULL, @AuditAction, @ModuleName, NULL, NULL,
                    NULL, NULL, @ipadd, @dinfo, @CurrentDate);
        END
    END TRY
    BEGIN CATCH
        -- Capture error details before anything else can overwrite them
        SELECT @ErrNumber    = ERROR_NUMBER(),
               @ErrMessage   = ERROR_MESSAGE(),
               @ErrLine      = ERROR_LINE(),
               @ErrProcedure = ISNULL(ERROR_PROCEDURE(), OBJECT_NAME(@@PROCID));
        SET @StatusCode = 500;
        SET @Message    = N'An unexpected error occurred. Please contact support with the reference id.';
        SET @DataJson   = NULL;
        -- Logging must never break the response (@ReferenceId is the trace_id)
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@ReferenceId, @ErrProcedure, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Intentionally ignored: the 500 response is still returned
        END CATCH
    END CATCH
    -- -----------------------------------------
    -- Step 6: Build the error object (failures only)
    -- -----------------------------------------
    IF @StatusCode <> 200
    BEGIN
        SET @ErrorCode = CASE @StatusCode
                             WHEN 400 THEN 'BAD_REQUEST'
                             WHEN 401 THEN 'UNAUTHORIZED'
                             WHEN 403 THEN 'FORBIDDEN'
                             WHEN 404 THEN 'NOT_FOUND'
                             ELSE          'INTERNAL_SERVER_ERROR'
                         END;
        SET @ErrorJson =
        (
            SELECT @ErrorCode AS code,
                   @Message   AS details
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );
    END
    -- -----------------------------------------
    -- Step 7: Build and return the response envelope
    -- -----------------------------------------
    SET @Timestamp = CONCAT(CONVERT(VARCHAR(33), SYSUTCDATETIME(), 127), 'Z');
    SET @ResponseJson =
    (
        SELECT  CASE WHEN @StatusCode = 200 THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS success,
                @StatusCode              AS statusCode,
                @Message                 AS message,
                JSON_QUERY(@DataJson)    AS data,
                JSON_QUERY(@ErrorJson)   AS error,
                @ReferenceId             AS referenceId,
                @Timestamp               AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS Response;
END
GO
