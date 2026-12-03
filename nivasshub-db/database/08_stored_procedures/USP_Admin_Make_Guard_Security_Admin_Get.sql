/****** Object:  StoredProcedure [dbo].[USP_Admin_Make_Guard_Security_Admin_Get]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
/* =============================================================================
   Author       : Venkata Ramana
   Created By   : Venkata Ramana
   Create Date  : 2026-10-25
   Modified By  : Venkata Ramana
   Modified Date: 2026-10-25
   Modified By  : <Name>
   Modified Date: <YYYY-MM-DD>
   Description  : Returns the data required to render the "Register Guard /
                  Security Admin" screen for a logged-in admin user.
                    1. Validates the admin session token.
                    2. Authorizes the caller (role must hold ANY of the
                       permissions 85, 86, 87, 88).
                    3. Returns society vendor details:
                         - Super admin (admin_user_id = 21): details for
                           all societies.
                         - Any other admin: details for the admin's own
                           active society only.
   Parameters   : @session_token  VARCHAR(MAX)  Session token issued at login.
                                                 Required.
   Returns      : A single row with a single column [ResponseJson] containing
                  a JSON envelope:
                  {
                    "success"    : true | false,
                    "statusCode" : 200,
                    "message"    : "Success",
                    "data"       : { "vendorDetails": <json>, "societies": <json> },
                    "error"      : { "code": "<ERROR_CODE>", "referenceId": "<guid>" },
                    "timestamp"  : "2026-01-01T10:00:00.000Z"
                  }
                  HTTP status codes used:
                    200  OK                      Request succeeded.
                    400  Bad Request             Session token is missing.
                    401  Unauthorized            Session invalid or expired.
                    403  Forbidden               Caller lacks the required permission.
                    404  Not Found               No active society for the admin.
                    500  Internal Server Error   Unexpected failure. Details are
                                                 never exposed; the client gets
                                                 a referenceId to quote to support.
   Notes        : - This is a read-only procedure. The transaction exists only
                    to keep all reads consistent and to follow the project
                    standard (BEGIN TRAN / COMMIT / ROLLBACK).
                  - NOLOCK is deliberately NOT used: authorization and
                    society scoping must read committed data only.
   Change Log   :
   -----------------------------------------------------------------------------
   Date         Author            Description
   -----------------------------------------------------------------------------
   2026-10-25 Venkata Ramana    Initial version.
   2026-10-25 Venkata Ramana    - Fixed invalid syntax: SELECT passed directly
                                    as a function argument; value is now read
                                    into @SocietyId first.
                                  - Removed unused variable @socid and leftover
                                    SSMS template placeholders.
                                  - Removed NOLOCK from the admin lookup.
                                  - Added TRY/CATCH with BEGIN/COMMIT/ROLLBACK.
                                  - Added 404 when the admin has no active society.
                                  - Replaced the response with a standard
                                    JSON envelope (success, statusCode,
                                    message, data, error, timestamp).
                                  - Renamed @CountryJson to @VendorDetailsJson
                                    (the variable holds vendor details).
                                  - Replaced magic number 21 with @SuperAdminId.
                                  - Corrected misspelt words in comments.
   ============================================================================= */
CREATE   PROCEDURE [dbo].[USP_Admin_Make_Guard_Security_Admin_Get]
    @session_token VARCHAR(MAX)
AS
BEGIN
    /* -------------------------------------------------------------------------
       Session settings
       NOCOUNT   : suppress "rows affected" messages so they do not interfere
                   with the result set.
       XACT_ABORT: any run-time error dooms the transaction and rolls it back
                   automatically, which keeps CATCH handling predictable.
       ------------------------------------------------------------------------- */
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    /* -------------------------------------------------------------------------
       Response variables
       ------------------------------------------------------------------------- */
    DECLARE @StatusCode        INT              = 200;               -- HTTP status code
    DECLARE @Message           NVARCHAR(500)    = N'Success';        -- Human-readable message
    DECLARE @ErrorCode         VARCHAR(50)      = NULL;              -- Machine-readable error code
    DECLARE @ReferenceId       UNIQUEIDENTIFIER = NULL;              -- Support reference (500 errors only)
    /* -------------------------------------------------------------------------
       Configuration
       ------------------------------------------------------------------------- */
    DECLARE @PassPhrase        VARCHAR(100)     = 'KTS';             -- TODO: move to secure storage (never hardcode)
    DECLARE @CurrentDate       DATETIME         = GETDATE();         -- Computed once; GETDATE() is not allowed
                                                                     -- inside fn_ValidateAdminSession
    DECLARE @SuperAdminId      BIGINT           = 21;                -- TODO: replace with a role/flag check
    /* -------------------------------------------------------------------------
       Session / authorization variables
       ------------------------------------------------------------------------- */
    DECLARE @AdminId           BIGINT           = NULL;              -- Admin who owns the session
    DECLARE @RoleId            BIGINT           = NULL;              -- Role of the session owner (authorization)
    DECLARE @SocietyId         BIGINT           = NULL;              -- Society the admin belongs to
    DECLARE @FnErrorCode       INT              = NULL;              -- Status returned by the session function
    DECLARE @FnErrorMsg        VARCHAR(500)     = NULL;              -- Message returned by the session function
    /* -------------------------------------------------------------------------
       Payload variables
       ------------------------------------------------------------------------- */
    DECLARE @VendorDetailsJson NVARCHAR(MAX)    = NULL;              -- Society vendor details payload
    DECLARE @SocietiesJson     NVARCHAR(MAX)    = NULL;              -- Active societies (super admin only)
    DECLARE @ResponseJson      NVARCHAR(MAX)    = NULL;              -- Final response envelope
    BEGIN TRY
        BEGIN TRANSACTION;
        /* ---------------------------------------------------------------------
           Step 1: Input validation
           --------------------------------------------------------------------- */
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'SESSION_TOKEN_REQUIRED';
            SET @Message    = N'Session token is required.';
        END
        /* ---------------------------------------------------------------------
           Step 2: Session validation
           The function returns the admin, the role and its own verdict
           (e.g. 401 when expired). If it returns no row, @FnErrorCode stays
           NULL and the session is treated as invalid.
           --------------------------------------------------------------------- */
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
                -- Function returned nothing: treat as an invalid session.
                SET @StatusCode = 401;
                SET @ErrorCode  = 'SESSION_INVALID';
                SET @Message    = N'Invalid or expired session.';
            END
            ELSE IF @FnErrorCode <> 200
            BEGIN
                -- Pass through the function's verdict.
                SET @StatusCode = @FnErrorCode;
                SET @ErrorCode  = 'SESSION_VALIDATION_FAILED';
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
            END
        END
        /* ---------------------------------------------------------------------
           Step 3: Authorization
           The role must hold ANY ONE of the permissions that allow viewing
           the Register Guard screen:
             85, 86, 87, 88
           No NOLOCK: authorization must read committed data.
           --------------------------------------------------------------------- */
        IF @StatusCode = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Role_Permissions AS rp
                           WHERE  rp.role_id       = @RoleId
                             AND  rp.permission_id IN (85, 86, 87, 88))
        BEGIN
            SET @StatusCode = 403;
            SET @ErrorCode  = 'FORBIDDEN';
            SET @Message    = N'You are not allowed to perform this operation.';
        END
        /* ---------------------------------------------------------------------
           Step 4: Fetch data
           Super admin : details for all societies (function called with the
                         super admin id, as in the original logic).
           Other admin : details scoped to the admin's own active society.
           --------------------------------------------------------------------- */
        IF @StatusCode = 200
        BEGIN
            IF @AdminId = @SuperAdminId
            BEGIN
                SET @VendorDetailsJson = dbo.fn_GetSocietyVendorDetails(@SuperAdminId);
                -- TODO: populate the active societies list for the super admin.
                -- Table and column names are assumed; adjust to your schema.
                -- SET @SocietiesJson = (SELECT s.society_id,
                --                              s.society_name
                --                       FROM   dbo.Niv_Societies AS s
                --                       WHERE  s.is_active = 'A'
                --                       FOR JSON PATH);
            END
            ELSE
            BEGIN
                -- Resolve the admin's active society first. A function argument
                -- cannot be a SELECT statement in T-SQL.
                SELECT TOP (1)
                       @SocietyId = au.society_id
                FROM   dbo.Niv_Admin_Users AS au
                WHERE  au.admin_user_id = @AdminId
                  AND  au.is_active     = 'A';
                IF @SocietyId IS NULL
                BEGIN
                    SET @StatusCode = 404;
                    SET @ErrorCode  = 'SOCIETY_NOT_FOUND';
                    SET @Message    = N'No active society is assigned to this admin.';
                END
                ELSE
                BEGIN
                    SET @VendorDetailsJson = dbo.fn_GetSocietyVendorDetails(@SocietyId);
                END
            END
        END
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        /* ---------------------------------------------------------------------
           Roll back any open transaction first. XACT_ABORT may already have
           doomed it, so check the state instead of assuming.
           --------------------------------------------------------------------- */
        IF XACT_STATE() <> 0
        BEGIN
            ROLLBACK TRANSACTION;
        END
        -- Reset payloads so no partial data leaks into an error response.
        SET @VendorDetailsJson = NULL;
        SET @SocietiesJson     = NULL;
        -- Never expose internal error text to the client. Give a reference id
        -- that support can use to find the real error in the log.
        SET @ReferenceId = NEWID();
        SET @StatusCode  = 500;
        SET @ErrorCode   = 'INTERNAL_SERVER_ERROR';
        SET @Message     = N'An unexpected error occurred. Please contact support with the reference id.';
        -- TODO: log the real error against @ReferenceId (adapt to your table).
        -- The insert is safe here because the transaction is already rolled back.
        -- INSERT INTO dbo.Error_Log
        --        (reference_id, procedure_name, error_number, error_severity, error_line, error_message, logged_at)
        -- VALUES (@ReferenceId, OBJECT_NAME(@@PROCID), ERROR_NUMBER(), ERROR_SEVERITY(), ERROR_LINE(), ERROR_MESSAGE(), SYSUTCDATETIME());
    END CATCH
    /* -------------------------------------------------------------------------
       Build the response envelope (single JSON object).
       - success    : true only for HTTP 2xx.
       - data       : populated on success, null otherwise.
       - error      : populated on failure, null otherwise.
       - JSON_QUERY : embeds the payloads as JSON instead of escaped strings.
                      Requires fn_GetSocietyVendorDetails to return valid JSON.
       ------------------------------------------------------------------------- */
    SET @ResponseJson =
    (
        SELECT CASE WHEN @StatusCode BETWEEN 200 AND 299 THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END
                                                                                   AS [success],
               @StatusCode                                                         AS [statusCode],
               @Message                                                            AS [message],
               JSON_QUERY(CASE WHEN @StatusCode = 200 THEN @VendorDetailsJson END) AS [data.vendorDetails],
               JSON_QUERY(CASE WHEN @StatusCode = 200 THEN @SocietiesJson     END) AS [data.societies],
               CASE WHEN @StatusCode <> 200 THEN @ErrorCode                    END AS [error.code],
               CASE WHEN @StatusCode = 500  THEN CONVERT(VARCHAR(36), @ReferenceId) END
                                                                                   AS [error.referenceId],
               CONVERT(VARCHAR(23), SYSUTCDATETIME(), 126) + 'Z'                   AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS ResponseJson;
END
GO
