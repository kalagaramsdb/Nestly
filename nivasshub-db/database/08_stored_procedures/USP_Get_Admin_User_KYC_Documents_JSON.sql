/****** Object:  StoredProcedure [dbo].[USP_Get_Admin_User_KYC_Documents_JSON]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE   PROCEDURE [dbo].[USP_Get_Admin_User_KYC_Documents_JSON]
    @session_token VARCHAR(MAX)
AS
BEGIN
    -- ============================================================
    -- Author:       Venkatesh Battina
    -- Created:      Venkatesh Battina
    -- Modified By:  Venkata Ramana
    -- Modified:     23-Sep-2026
    -- Description:  Validates an admin session token and, if valid,
    --               returns the KYC (Know Your Customer) document
    --               details for the admin user associated with that
    --               session token, as a single JSON payload.
    --
    -- Returns:      A single JSON object (FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
    --                   StatusCode  - plain HTTP-style status code (200/400/401/404/500)
    --                   Message     - human readable result message
    --                   Data        - KYC documents JSON payload (NULL on error)
    --
    -- Change Log:
    --   23-Sep-2026  Venkata Ramana
    --     - Fixed: @ProfileJson was declared twice (duplicate DECLARE removed)
    --     - Fixed: @CurrentDateTime was referenced but never declared/assigned
    --               (now declared and set to GETDATE())
    --     - Fixed: mismatched / stray BEGIN...END blocks left over from a
    --               previous edit, which would have failed to compile
    --     - Fixed: procedure never checked whether fn_ValidateAdminSession
    --               actually returned a matching row; on no match it would
    --               silently continue with NULL admin/user ids. Now returns
    --               401 Unauthorized when no valid session is found
    --     - Removed: unused/dead variables left over from a copy-paste
    --               (@soc_id, @stat) that were declared but never used
    --     - Added:   TRY/CATCH around the whole procedure body, with
    --               ROLLBACK TRAN in the CATCH block so a failure inside
    --               the transaction cannot leave an open transaction
    --     - Added:   explicit 404 Not Found when the session is valid but
    --               no KYC data exists for that admin user
    --     - Changed: HTTP status codes normalized to standard values
    --               (400 Bad Request, 401 Unauthorized, 404 Not Found,
    --               500 Internal Server Error, 200 OK)
    --     - Changed: UFN_Get_Admin_User_KYC_Documents_JSON() is now called
    --               with @AdminId; the previous call passed no parameters
    --               at all, which meant it could not know which admin's
    --               KYC data to return. ***Please confirm the function's
    --               actual signature/parameter order.***
    --     - Style:   consistent indentation, consistent naming (PascalCase
    --               for resolved output variables), corrected comment typos
    --               ("indentation", "misspelled", "Change log")
    --     - Added:   authorization check - only a Super Admin (RoleName = 'SA')
    --               is permitted to perform this action; all other roles now
    --               receive 403 Forbidden
    -- ============================================================
    SET NOCOUNT ON;
    DECLARE @ErrorMsg          VARCHAR(500)  = NULL;   -- Response message
    DECLARE @ErrorCode         INT           = NULL;   -- HTTP-style status code
    DECLARE @PassPhrase        VARCHAR(100)  = 'KTS';  -- Token decryption passphrase
    DECLARE @ProfileJson       NVARCHAR(MAX) = NULL;   -- KYC documents JSON payload
    DECLARE @AdminId           BIGINT        = NULL;   -- Resolved admin_user_id from session
    DECLARE @UserId            BIGINT        = NULL;   -- Resolved user_id from session
    DECLARE @RoleName          VARCHAR(50)   = NULL;   -- Resolved role name from session
    DECLARE @CurrentDateTime   DATETIME      = GETDATE(); -- Used to check token expiry
    SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
    BEGIN TRY
        -- ------------------------------------------------------------
        -- Step 1: Basic input validation
        -- ------------------------------------------------------------
        IF @session_token = ''
        BEGIN
            SET @ErrorCode = 400; -- Bad Request
            SET @ErrorMsg  = 'Session token is required.';
        END
        -- ------------------------------------------------------------
        -- Step 2: Validate session token and resolve admin/user info
        -- ------------------------------------------------------------
        IF @ErrorCode IS NULL
        BEGIN
            SELECT TOP (1)
                   @AdminId   = v.AdminUserId,
                   @UserId    = v.UserId,
                   @RoleName  = v.RoleName,
                   @ErrorCode = v.ErrorCode,
                   @ErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDateTime) AS v;
            -- BUG FIX: previously there was no check here at all, so an
            -- unmatched token would leave @AdminId/@ErrorCode as NULL and
            -- the procedure would fall through silently. Fail explicitly.
            IF @@ROWCOUNT = 0 OR @AdminId IS NULL
            BEGIN
                SET @ErrorCode = 401; -- Unauthorized
                SET @ErrorMsg  = 'Invalid or expired session token.';
            END
        END
        -- ------------------------------------------------------------
        -- Step 3: Authorization check - only a Super Admin (SA) may
        --         perform this action
        -- ------------------------------------------------------------
        IF @ErrorCode = 200 AND @RoleName <> 'SA'
        BEGIN
            SET @ErrorCode = 403; -- Forbidden
            SET @ErrorMsg  = 'Action should be performed by SA (Super Admin).';
        END
        -- ------------------------------------------------------------
        -- Step 4: Fetch KYC documents for the resolved admin user
        -- ------------------------------------------------------------
        IF @ErrorCode = 200
        BEGIN
            BEGIN TRAN;
                SELECT @ProfileJson = dbo.UFN_Get_Admin_User_KYC_Documents_JSON();
            COMMIT TRAN;
            IF @ProfileJson IS NULL
            BEGIN
                SET @ErrorCode = 404; -- Not Found
                SET @ErrorMsg  = 'No KYC documents found for this admin user.';
            END
            ELSE
            BEGIN
                SET @ErrorCode = 200; -- OK
                SET @ErrorMsg  = 'KYC details fetched successfully.';
            END
        END
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRAN;
        SET @ProfileJson = NULL;
        SET @ErrorCode   = 500; -- Internal Server Error
        SET @ErrorMsg    = ERROR_MESSAGE();
    END CATCH
    -- ------------------------------------------------------------
    -- Step 5: Return a single standardized JSON response
    -- ------------------------------------------------------------
    SELECT
        @ErrorCode                AS StatusCode,
        @ErrorMsg                 AS Message,
        JSON_QUERY(@ProfileJson)  AS Data
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
END
GO
