/****** Object:  StoredProcedure [dbo].[USP_Admin_Register_Guard_Get]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
/* =====================================================================
   OPTIONAL SCHEMA (BCNF) - recommended so permission IDs are not hard-coded
   ---------------------------------------------------------------------
   Niv_Permission            (permission_id PK, permission_code UNIQUE)
   Niv_Operation             (operation_id PK, operation_code UNIQUE)
   Niv_Operation_Permission  (operation_id FK, permission_id FK,
                              PRIMARY KEY (operation_id, permission_id))
   Niv_Role_Permissions      (role_id FK, permission_id FK,
                              PRIMARY KEY (role_id, permission_id))
   Every table has only its key(s) and attributes that depend on the
   whole key and nothing else, so each determinant is a candidate key
   (BCNF). Once these exist, replace the @RequiredPermission table
   variable in the procedure with a join on Niv_Operation_Permission
   filtered by operation_code = 'GUARD_REGISTER_VIEW'.
   ===================================================================== */
CREATE   PROCEDURE [dbo].[USP_Admin_Register_Guard_Get]
    @session_token VARCHAR(512)                 -- Bounded (was VARCHAR(MAX)); tokens are short
AS
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  <original creation date>
-- Modified by:  Venkata Ramana
-- Modified on:  2026-10-24
-- Description:  Validates an admin session, checks that the admin's role
--               holds at least one of the permissions required to register
--               a guard, and returns the country master data used to
--               populate the "Register Guard" screen. For admin id 21 the
--               list of active societies is also returned.
--
-- Parameters:
--   @session_token  VARCHAR(512)  Admin session token (required)
--
-- Returns:      ONE result set, ONE column (response_json) holding a JSON
--               envelope:
--               {
--                 "success"    : true | false,
--                 "statusCode" : 200 | 400 | 401 | 403 | 404 | 500,
--                 "message"    : "<human readable text>",
--                 "data"       : <country master JSON> | null,
--                 "societies"  : [ { "soc_id": n, "society_name": "..." } ]
--                                (ONLY present for admin id 21; omitted for
--                                 every other admin),
--                 "meta"       : { "timestamp": "<UTC ISO-8601>",
--                                  "referenceId": "<GUID, only on 500>" }
--               }
--
-- HTTP status codes used:
--   200 OK            Session valid, permitted, data returned
--   400 Bad Request   Session token missing
--   401 Unauthorized  Session invalid / expired / not found
--   403 Forbidden     Role lacks the required permission
--   404 Not Found     Country master data is empty
--   500 Server Error  Unexpected failure (details hidden from the client)
--
-- Change log:
--   2026-10-24  Venkata Ramana
--     - ADD: for admin id 21, active societies (soc_id, decrypted
--            society_name) are returned in the envelope as "societies".
--            All other admins get country master only (no "societies" key).
--     - FIX: removed identical if/else branches around fn_GetCountryMasterJson.
--     - FIX: society decryption uses @PassPhrase instead of a second literal.
--   2026-10-22  Venkata Ramana
--     - FIX: procedure never returned anything; now returns a JSON envelope.
--     - FIX: if the session function returned no row, @ErrorCode stayed NULL
--            and the call silently "succeeded"; now returns 401.
--     - FIX: permission failure returned 400; now 403 Forbidden.
--     - FIX: removed WITH (NOLOCK) on the authorization lookup (dirty reads
--            could grant or deny access incorrectly).
--     - FIX: @session_token reduced from VARCHAR(MAX) to VARCHAR(512).
--     - FIX: removed unused variables (@admin_id, @uid, @ProfileJson renamed).
--     - FIX: country JSON now validated (NULL / invalid JSON handled).
--     - ADD: SET XACT_ABORT ON, TRY/CATCH, BEGIN TRAN / COMMIT / ROLLBACK.
--     - ADD: permission IDs held in one table variable instead of a
--            hard-coded IN (...) list (BCNF-ready, see header script).
--     - ADD: schema-qualified objects, CREATE OR ALTER, consistent indentation.
--     - FIX: spelling corrections in comments.
--     - NOTE: passphrase is still a literal; move it to a secure store
--            (e.g. config table with restricted access / Key Vault).
-- =============================================
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;                          -- Any runtime error dooms the transaction
    ------------------------------------------------------------------
    -- Variable declarations
    ------------------------------------------------------------------
    DECLARE @StatusCode     INT              = 200;             -- HTTP-style status
    DECLARE @Message        NVARCHAR(500)    = N'Success';      -- Response message
    DECLARE @ReferenceId    UNIQUEIDENTIFIER = NULL;            -- Support reference for 500 errors
    DECLARE @PassPhrase     VARCHAR(100)     = 'KTS';           -- TODO: move to secure storage
    DECLARE @CurrentDate    DATETIME         = GETDATE();       -- Computed once; GETDATE() is not allowed
                                                                -- inside fn_ValidateAdminSession
    DECLARE @AdminId        BIGINT           = NULL;            -- Admin who owns the session
    DECLARE @RoleId         BIGINT           = NULL;            -- Role of the session owner (used for authorization)
    DECLARE @FnErrorCode    INT              = NULL;            -- Status returned by the session function
    DECLARE @FnErrorMsg     VARCHAR(500)     = NULL;            -- Message returned by the session function
    DECLARE @CountryJson    NVARCHAR(MAX)    = NULL;            -- Country master payload
    DECLARE @SocietiesJson  NVARCHAR(MAX)    = NULL;            -- Active societies (admin 21 only)
    DECLARE @ResponseJson   NVARCHAR(MAX)    = NULL;            -- Final envelope
    -- Permissions that allow viewing the Register Guard screen (ANY of these).
    DECLARE @RequiredPermission TABLE (permission_id BIGINT NOT NULL PRIMARY KEY);
    INSERT INTO @RequiredPermission (permission_id)
    VALUES (3), (23), (43), (63);
    SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
    BEGIN TRY
        BEGIN TRANSACTION;
        --------------------------------------------------------------
        -- Step 1: Input validation
        --------------------------------------------------------------
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Session token is required.';
        END
        --------------------------------------------------------------
        -- Step 2: Session validation (authentication)
        --------------------------------------------------------------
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
                -- Pass through the function's verdict (e.g. 401 expired)
                SET @StatusCode = @FnErrorCode;
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
            END
        END
        --------------------------------------------------------------
        -- Step 3: Authorization (role must hold at least one permission)
        --------------------------------------------------------------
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
        --------------------------------------------------------------
        -- Step 4: Fetch payload
        --------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SET @CountryJson = dbo.fn_GetCountryMasterJson();
            IF @CountryJson IS NULL OR LTRIM(RTRIM(@CountryJson)) = N''
            BEGIN
                SET @StatusCode = 404;
                SET @Message    = N'Country master data not found.';
            END
            ELSE IF ISJSON(@CountryJson) = 0
            BEGIN
                SET @StatusCode  = 500;
                SET @ReferenceId = NEWID();
                SET @Message     = N'Country master data is malformed.';
                SET @CountryJson = NULL;
            END
        END
        --------------------------------------------------------------
        -- Step 4b: Active societies (admin id 21 only)
        --------------------------------------------------------------
        IF @StatusCode = 200 AND @AdminId = 21
        BEGIN
            SET @SocietiesJson =
            (
                SELECT s.soc_id                                                            AS [soc_id],
                       CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, s.society_name)) AS [society_name]
                FROM   dbo.Niv_Society_Registrations AS s WITH (NOLOCK)
                WHERE  s.isactive = 'A'
                FOR JSON PATH, INCLUDE_NULL_VALUES
            );
            SET @SocietiesJson = ISNULL(@SocietiesJson, N'[]');     -- FOR JSON returns NULL on zero rows
        END
        COMMIT TRANSACTION;                     -- Read-only work; commit also on business failures
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        SET @StatusCode    = 500;
        SET @ReferenceId   = NEWID();
        SET @Message       = N'An unexpected error occurred. Please contact support with the reference id.';
        SET @CountryJson   = NULL;
        SET @SocietiesJson = NULL;
        -- TODO: log ERROR_NUMBER(), ERROR_SEVERITY(), ERROR_STATE(),
        --       ERROR_PROCEDURE(), ERROR_LINE(), ERROR_MESSAGE() and
        --       @ReferenceId to your error-log table. Never return them to the client.
    END CATCH;
    ------------------------------------------------------------------
    -- Step 5: Build the JSON response envelope
    ------------------------------------------------------------------
    IF @SocietiesJson IS NOT NULL
    BEGIN
        -- Admin 21: country master + societies
        SET @ResponseJson =
        (
            SELECT CAST(CASE WHEN @StatusCode = 200 THEN 1 ELSE 0 END AS BIT)      AS [success],
                   @StatusCode                                                      AS [statusCode],
                   @Message                                                         AS [message],
                   JSON_QUERY(@CountryJson)                                         AS [data],
                   JSON_QUERY(@SocietiesJson)                                       AS [societies],
                   CONVERT(VARCHAR(33), SYSUTCDATETIME(), 127) + 'Z'                AS [meta.timestamp],
                   @ReferenceId                                                     AS [meta.referenceId]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    ELSE
    BEGIN
        -- Everyone else: country master only (no "societies" key at all)
        SET @ResponseJson =
        (
            SELECT CAST(CASE WHEN @StatusCode = 200 THEN 1 ELSE 0 END AS BIT)      AS [success],
                   @StatusCode                                                      AS [statusCode],
                   @Message                                                         AS [message],
                   JSON_QUERY(@CountryJson)                                         AS [data],       -- NULL on failure
                   CONVERT(VARCHAR(33), SYSUTCDATETIME(), 127) + 'Z'                AS [meta.timestamp],
                   @ReferenceId                                                     AS [meta.referenceId]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    SELECT @ResponseJson AS response_json;      -- Single, predictable output column
    RETURN 0;
END
GO
