/****** Object:  StoredProcedure [dbo].[USP_Admin_Make_Guard_Security_Admin]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-10-26
-- Modified:    2026-10-28
-- Description: Creates a login (Niv_Users) and an admin mapping (Niv_Admin_Users)
--              for a vendor so that the vendor's guard can act as the
--              "Guard Security Admin" of a society.
--
--              Who can call it:
--                * Super admin (AdminUserId = 21) -> must pass @socid.
--                * Society admin                  -> society is taken from the
--                                                    admin's own active mapping;
--                                                    @socid is ignored.
--              Caller must hold at least one of the permissions 85, 86, 87, 88.
--
--              Username  : <Society Name>GSECA
--              Password  : system generated, random, temporary (returned ONCE
--                          in the response; stored encrypted).
--
-- Parameters:  @session_token  VARCHAR(512)  Admin session token (required)
--              @ipadd          VARCHAR(500)  Caller IP address (required)
--              @dinfo          VARCHAR(500)  Caller device information (required)
--              @vendorid       BIGINT        Vendor to be made security admin (required)
--              @socid          BIGINT        Society id (required for super admin only)
--
-- Returns:     Single JSON document (one row, one column "json_response").
--
--              Success (HTTP 201 Created)
--              {
--                "success": true,
--                "status_code": 201,
--                "message": "Guard security admin created successfully.",
--                "data": {
--                  "username": "SunriseApartmentsGSECA",
--                  "temporary_password": "NIV_9F3A1C77B20D"
--                },
--                "reference_id": "<guid>",
--                "timestamp": "2026-10-26T10:15:30.123Z"
--              }
--
--              Error
--              {
--                "success": false,
--                "status_code": 400|401|403|404|409|500,
--                "message": "Human readable message",
--                "error": { "code": "VALIDATION_ERROR", "field": "vendorid" },
--                "reference_id": "<guid>",
--                "timestamp": "2026-10-26T10:15:30.123Z"
--              }
--
--              HTTP status codes used:
--                201 Created            - user + admin mapping created
--                400 Bad Request        - missing / invalid input
--                401 Unauthorized       - invalid or expired session
--                403 Forbidden          - no permission / not mapped to a society
--                404 Not Found          - society or vendor not found / inactive
--                409 Conflict           - username already exists
--                500 Internal Server Error - unexpected failure (see reference_id)
--
-- Change log:
--   2026-10-26  Venkata Ramana  Refactored:
--     1. FIX  @Now was used but never declared (procedure failed to compile/run).
--     2. FIX  INSERT into Niv_Users had 16 columns but only 14 values; column
--             list aligned with values.
--     3. FIX  Society / vendor not found produced a NULL username / NULL name and
--             a broken insert; now validated and returned as 404.
--     4. FIX  Non-super-admin with no active society mapping now returns 403
--             instead of silently continuing with society id 0.
--     5. FIX  Duplicate username is now detected and returned as 409.
--     6. FIX  Both inserts are wrapped in ONE transaction (all or nothing).
--     7. FIX  Password was predictable ('NIV_' + yyyymmdd); now random.
--     8. FIX  session_timeout_mins was inserted as string '43200'; now INT.
--     9. FIX  Misspelt names corrected (@retrivedsocid -> @RetrievedSocId, etc.).
--    10. CHG  Added TRY/CATCH, XACT_ABORT, BEGIN/COMMIT/ROLLBACK TRAN.
--    11. CHG  Response is now a standard JSON envelope with proper HTTP codes;
--             success returns 201 and includes username + temporary password.
--    12. CHG  Removed NOLOCK (dirty reads) and needless ROWLOCK hints; added
--             UPDLOCK/HOLDLOCK on the duplicate check to avoid race conditions.
--    13. CHG  Hard-coded values moved to named constants; unused variables removed.
--    14. NEW  Unexpected DB errors are written to Niv_Error_Log (trace_id = reference_id
--             returned to the caller). Logging failure never masks the original error.
--    15. NEW  Successful creation is written to Niv_Admin_Audit_Logs inside the same
--             transaction. The password is NEVER written to the audit log.
--    16. FIX  Msg 257 (varchar -> varbinary): vendor name/phone/country code are now copied
--             with INSERT ... SELECT from Niv_Vendor instead of via typed variables;
--             vendor name removed from the audit JSON (PII / may be encrypted).
--   2026-10-28  Venkata Ramana  Fix:
--    17. FIX  Error 515 "Cannot insert NULL into column 'user_type'": user_type is now
--             inserted (@UserType constant = 'SECA'). mobile_verified (the other column
--             missing from the original insert) is also inserted (@MobileVerified = 'Y').
-- =============================================
CREATE PROCEDURE [dbo].[USP_Admin_Make_Guard_Security_Admin]
    @session_token VARCHAR(512),
    @ipadd         VARCHAR(500),
    @dinfo         VARCHAR(500),
    @vendorid      BIGINT,
    @socid         BIGINT = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    -- -----------------------------------------------------------------
    -- Response variables
    -- -----------------------------------------------------------------
    DECLARE @StatusCode  INT            = 200;                 -- 200 = "no error so far"; 201 is set only after COMMIT
    DECLARE @ErrorCode   VARCHAR(50)    = NULL;
    DECLARE @ErrorField  VARCHAR(100)   = NULL;
    DECLARE @Message     NVARCHAR(2048) = N'';
    DECLARE @ReferenceId VARCHAR(36)    = CONVERT(VARCHAR(36), NEWID());
    DECLARE @Now         DATETIME       = GETDATE();
    -- -----------------------------------------------------------------
    -- Constants (change here, not in the body)
    -- -----------------------------------------------------------------
    DECLARE @PassPhrase               VARCHAR(100) = 'KTS';    -- NOTE: move out of code (config / key store) when possible
    DECLARE @SuperAdminId             BIGINT       = 21;
    DECLARE @GuardSecurityAdminRoleId BIGINT       = 3;
    DECLARE @SessionTimeoutMins       INT          = 43200;    -- 30 days (confirm this is intended)
    DECLARE @UserType                 VARCHAR(20)  = 'SECA';   -- TODO-CONFIRM: must match an existing user_type value / CHECK constraint
    DECLARE @MobileVerified           CHAR(1)      = 'Y';      -- TODO-CONFIRM: 'Y' or 'N' per your business rule
    -- -----------------------------------------------------------------
    -- Working variables
    -- -----------------------------------------------------------------
    DECLARE @RoleId          BIGINT        = NULL;
    DECLARE @AdminId         BIGINT        = NULL;
    DECLARE @FnErrorCode     INT           = NULL;
    DECLARE @FnErrorMsg      VARCHAR(500)  = NULL;
    DECLARE @RetrievedSocId  BIGINT        = 0;
    DECLARE @ResolvedSocId   BIGINT        = 0;
    DECLARE @SocietyName     VARCHAR(200)  = NULL;
    DECLARE @Username        VARCHAR(200)  = NULL;
    DECLARE @UserPwd         VARCHAR(200)  = NULL;
    DECLARE @NewUserId       BIGINT        = NULL;
    DECLARE @NewValueJson    NVARCHAR(MAX) = NULL;
    -- Audit log constants
    DECLARE @AuditAction     VARCHAR(100)  = 'Security Admin Creation';
    DECLARE @AuditModule     VARCHAR(100)  = 'Admin';          -- TODO-CONFIRM
    DECLARE @AuditEntityType VARCHAR(100)  = 'Niv_Users';      -- TODO-CONFIRM
    DECLARE @AllowedPermissions TABLE (permission_id INT PRIMARY KEY);
    INSERT INTO @AllowedPermissions (permission_id)
    VALUES (85), (86), (87), (88);
    BEGIN TRY
        -- =============================================================
        -- STEP 1 : Input normalisation and validation  (HTTP 400)
        -- =============================================================
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        SET @vendorid      = ISNULL(@vendorid, 0);
        SET @socid         = ISNULL(@socid, 0);
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'session_token';
            SET @Message    = N'Session token is required.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'ip_address';
            SET @Message    = N'IP address is required.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'device_info';
            SET @Message    = N'Device information is required.';
        END
        ELSE IF @vendorid <= 0
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'vendorid';
            SET @Message    = N'Select a vendor to make security admin.';
        END
        -- =============================================================
        -- STEP 2 : Session validation  (HTTP 401 / 403)
        -- =============================================================
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @RoleId      = v.RoleId,
                   @AdminId     = v.AdminUserId,
                   @FnErrorCode = v.ErrorCode,
                   @FnErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @Now) AS v;
            IF @FnErrorCode IS NULL
            BEGIN
                SET @StatusCode = 401;
                SET @ErrorCode  = 'UNAUTHORIZED';
                SET @ErrorField = 'session_token';
                SET @Message    = N'Invalid or expired session.';
            END
            ELSE IF @FnErrorCode <> 200
            BEGIN
                SET @StatusCode = CASE WHEN @FnErrorCode BETWEEN 400 AND 499
                                       THEN @FnErrorCode
                                       ELSE 401
                                  END;
                SET @ErrorCode  = CASE WHEN @StatusCode = 403 THEN 'FORBIDDEN' ELSE 'UNAUTHORIZED' END;
                SET @ErrorField = 'session_token';
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
            END
        END
        -- =============================================================
        -- STEP 3 : Permission check  (HTTP 403)
        -- =============================================================
        IF @StatusCode = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Role_Permissions AS rp
                           JOIN   @AllowedPermissions      AS ap
                                  ON ap.permission_id = rp.permission_id
                           WHERE  rp.role_id = @RoleId)
        BEGIN
            SET @StatusCode = 403;
            SET @ErrorCode  = 'FORBIDDEN';
            SET @Message    = N'You are not allowed to perform this operation.';
        END
        -- =============================================================
        -- STEP 4 : Resolve the society  (HTTP 400 / 403)
        -- =============================================================
        IF @StatusCode = 200 AND @AdminId = @SuperAdminId
        BEGIN
            IF @socid <= 0
            BEGIN
                SET @StatusCode = 400;
                SET @ErrorCode  = 'VALIDATION_ERROR';
                SET @ErrorField = 'socid';
                SET @Message    = N'Select a society.';
            END
            ELSE
                SET @ResolvedSocId = @socid;
        END
        ELSE IF @StatusCode = 200
        BEGIN
            SELECT @RetrievedSocId = society_id
            FROM   dbo.Niv_Admin_Users
            WHERE  admin_user_id = @AdminId
              AND  is_active     = 'A';
            IF ISNULL(@RetrievedSocId, 0) = 0
            BEGIN
                SET @StatusCode = 403;
                SET @ErrorCode  = 'FORBIDDEN';
                SET @Message    = N'Your account is not mapped to an active society.';
            END
            ELSE
                SET @ResolvedSocId = @RetrievedSocId;
        END
        -- =============================================================
        -- STEP 5 : Society and vendor lookup  (HTTP 404)
        -- =============================================================
        IF @StatusCode = 200
        BEGIN
            SELECT @SocietyName = CONVERT(VARCHAR(200), DECRYPTBYPASSPHRASE(@PassPhrase, society_name))
            FROM   dbo.Niv_Society_Registrations
            WHERE  soc_id   = @ResolvedSocId
              AND  isactive = 'A';
            IF @SocietyName IS NULL OR LTRIM(RTRIM(@SocietyName)) = ''
            BEGIN
                SET @StatusCode = 404;
                SET @ErrorCode  = 'NOT_FOUND';
                SET @ErrorField = 'socid';
                SET @Message    = N'Society not found or inactive.';
            END
        END
        IF @StatusCode = 200
        BEGIN
            -- Only check existence; name / phone / country code are copied straight
            -- from Niv_Vendor in the INSERT ... SELECT in STEP 7.
            IF NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Vendor
                           WHERE  vendor_id       = @vendorid
                             AND  contract_status = 'A')
            BEGIN
                SET @StatusCode = 404;
                SET @ErrorCode  = 'NOT_FOUND';
                SET @ErrorField = 'vendorid';
                SET @Message    = N'Vendor not found or contract is not active.';
            END
        END
        -- =============================================================
        -- STEP 6 : Generate credentials
        -- =============================================================
        IF @StatusCode = 200
        BEGIN
            SET @Username = @SocietyName + 'GSECA';
            SET @UserPwd  = 'NIV_' + CONVERT(VARCHAR(12), CRYPT_GEN_RANDOM(6), 2);
        END
        -- =============================================================
        -- STEP 7 : Create user + admin mapping in ONE transaction
        -- =============================================================
        IF @StatusCode = 200
        BEGIN
            BEGIN TRANSACTION;
            IF EXISTS (SELECT 1
                       FROM   dbo.Niv_Users WITH (UPDLOCK, HOLDLOCK)
                       WHERE  user_id = @Username)
            BEGIN
                ROLLBACK TRANSACTION;
                SET @StatusCode = 409;
                SET @ErrorCode  = 'CONFLICT';
                SET @ErrorField = 'username';
                SET @Message    = N'A security admin login already exists for this society.';
            END
            ELSE
            BEGIN
                -- 17 columns, 17 values (user_type and mobile_verified now supplied).
                INSERT INTO dbo.Niv_Users
                       (user_id,   user_type,  name,                profile_pic_url, isactive,
                        email_verified, mobile_verified,
                        created_on, updated_on, last_login_at,
                        email,     mobile_number,
                        Password_hash, soc_id,  mobile_Country_Code, login_access)
                SELECT @Username,  @UserType,  v.name,             'N.A.',          'Y',
                       'A',        @MobileVerified,
                       @Now,       CAST(0 AS DATETIME), CAST(0 AS DATETIME),
                       ENCRYPTBYPASSPHRASE(@PassPhrase, 'N.A.'),
                       v.phone,
                       ENCRYPTBYPASSPHRASE(@PassPhrase, @UserPwd),
                       @ResolvedSocId, v.cont_code,        'N'
                FROM   dbo.Niv_Vendor AS v
                WHERE  v.vendor_id       = @vendorid
                  AND  v.contract_status = 'A';
                IF @@ROWCOUNT <> 1
                    THROW 50002, 'Niv_Users insert did not copy exactly one vendor row.', 1;
                SET @NewUserId = CAST(SCOPE_IDENTITY() AS BIGINT);
                IF @NewUserId IS NULL
                    THROW 50001, 'Niv_Users insert did not return an identity value.', 1;
                INSERT INTO dbo.Niv_Admin_Users
                       (user_id,    society_id,     role_id,                    is_active, mfa_enabled,
                        last_login_at, ip_allowlist, session_timeout_mins,      created_at, password_hash)
                VALUES (@NewUserId, @ResolvedSocId, @GuardSecurityAdminRoleId,  'A',       'N',
                        CAST(0 AS DATETIME), 'N.A.', @SessionTimeoutMins,       @Now,
                        ENCRYPTBYPASSPHRASE(@PassPhrase, @UserPwd));
                -- Audit trail (same transaction). Password deliberately excluded.
                SET @NewValueJson = (SELECT @NewUserId                AS user_id,
                                            @Username                 AS username,
                                            @vendorid                 AS vendor_id,
                                            @ResolvedSocId            AS society_id,
                                            @GuardSecurityAdminRoleId AS role_id
                                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
                INSERT INTO dbo.Niv_Admin_Audit_Logs
                       (admin_user_id, society_id,      action,       module_name,  entity_type,
                        entity_id,     old_value_json,  new_value_json, ip_address,  user_agent, created_at)
                VALUES (@AdminId,      @ResolvedSocId,  @AuditAction, @AuditModule, @AuditEntityType,
                        @NewUserId,    NULL,            @NewValueJson, @ipadd,      @dinfo,     @Now);
                COMMIT TRANSACTION;
                SET @StatusCode = 201;
                SET @Message    = N'Guard security admin created successfully.';
            END
        END
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        DECLARE @ErrNumber    INT            = ERROR_NUMBER();
        DECLARE @ErrMessage   NVARCHAR(4000) = ERROR_MESSAGE();
        DECLARE @ErrLine      INT            = ERROR_LINE();
        DECLARE @ErrProcedure NVARCHAR(200)  = ERROR_PROCEDURE();
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@ReferenceId,
                    ISNULL(@ErrProcedure, OBJECT_NAME(@@PROCID)),
                    @ErrNumber,
                    @ErrMessage,
                    @ErrLine,
                    GETDATE());
        END TRY
        BEGIN CATCH
            -- Intentionally ignored: logging must never hide the original failure.
        END CATCH;
        SET @StatusCode = 500;
        SET @ErrorCode  = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField = NULL;
        SET @Message    = N'Something went wrong. Please contact support with the reference id.';
        SET @UserPwd    = NULL;
    END CATCH;
    -- =================================================================
    -- STEP 8 : Single exit point - JSON response
    -- =================================================================
    IF @StatusCode = 201
    BEGIN
        SELECT (
            SELECT CAST(1 AS BIT)                                   AS [success],
                   @StatusCode                                      AS [status_code],
                   @Message                                         AS [message],
                   @Username                                        AS [data.username],
                   @UserPwd                                         AS [data.temporary_password],
                   @ReferenceId                                     AS [reference_id],
                   CONVERT(VARCHAR(23), SYSUTCDATETIME(), 126) + 'Z' AS [timestamp]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        ) AS json_response;
    END
    ELSE
    BEGIN
        SELECT (
            SELECT CAST(0 AS BIT)                                   AS [success],
                   @StatusCode                                      AS [status_code],
                   @Message                                         AS [message],
                   @ErrorCode                                       AS [error.code],
                   @ErrorField                                      AS [error.field],
                   @ReferenceId                                     AS [reference_id],
                   CONVERT(VARCHAR(23), SYSUTCDATETIME(), 126) + 'Z' AS [timestamp]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        ) AS json_response;
    END
END
GO
