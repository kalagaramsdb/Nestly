/****** Object:  StoredProcedure [dbo].[USP_Get_User_KYC_Documents_Json]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkatesh Battina
-- Created:      2026-09-23
-- Modified by:  Venkata Ramana
-- Modified date: 2026-09-25
-- Description:  Decrypts an encrypted user token to resolve the
--               calling user, validates that the user, their
--               society, and an active 'U' (User) role all exist,
--               and returns the user's KYC document list (via
--               dbo.fn_Get_User_KYC_Documents_Json) as a single
--               JSON response.
--
-- Returns:      A single JSON object via SELECT ... FOR JSON PATH:
--               {
--                   "statusCode": <int>,     -- HTTP-style status code
--                   "status":     "<success|error>",
--                   "success":    <bool>,
--                   "message":    "<string>",
--                   "data":       [ {...}, ... ] | null
--               }
--
-- Change Log:
-- -----------------------------------------------------------------
-- Date         Author              Description
-- -----------------------------------------------------------------
-- 2026-09-23   Venkata Ramana      Initial hardened version.
--                                  (undeclared @TokenBin, orphan
--                                  ROLLBACK, invalid GOTO, unsafe
--                                  LTRIM/RTRIM on varbinary, missing
--                                  final result set, double-encoded
--                                  JSON - all fixed.)
--
-- 2026-09-25   Venkata Ramana      Second-pass hardening.
--                                  BUGS FIXED:
--                                  1. @RoleId was assigned from a
--                                     query with no TOP/ORDER BY, so
--                                     if a user ever has more than
--                                     one role row for the same
--                                     society, the result was
--                                     nondeterministic. Added
--                                     TOP (1) with an explicit
--                                     ORDER BY role_id DESC
--                                     (adjust ordering if a
--                                     "most recent" column exists).
--                                  2. The CATCH block returned raw
--                                     ERROR_MESSAGE() to the caller,
--                                     leaking internal schema/logic
--                                     details. Now returns a generic
--                                     client-safe message; full
--                                     error detail is captured in
--                                     local variables, ready to be
--                                     written to a logging table if
--                                     one is added.
--                                  3. Added SET XACT_ABORT ON so
--                                     that any run-time error inside
--                                     the transaction reliably
--                                     transfers control to CATCH
--                                     instead of potentially leaving
--                                     an open transaction.
--                                  OTHER CHANGES:
--                                  - Switched ALTER PROCEDURE to
--                                    CREATE OR ALTER PROCEDURE so
--                                    the script is idempotent and
--                                    safe to redeploy.
--                                  - Normalized keyword casing,
--                                    indentation (4 spaces), and
--                                    semicolon usage throughout.
--                                  - Added additive "success" boolean
--                                    field to the response envelope
--                                    alongside the existing "status"
--                                    text field (non-breaking).
--                                  - NOTE (not fixed, needs schema
--                                    change): the token lookup does
--                                    CONVERT(DECRYPTBYPASSPHRASE(...))
--                                    row-by-row against every row in
--                                    NIV_User_Registration_Token,
--                                    which cannot use an index and
--                                    will not scale. Recommend
--                                    storing a deterministic hash of
--                                    the token for lookup instead.
--                                  - NOTE (not fixed): @PassPhrase is
--                                    still a hardcoded literal.
--                                    Recommend moving it to a secure
--                                    configuration/secret store.
--                                  - NOTE (not fixed): @CountryShortCode
--                                    is resolved but still unused in
--                                    the response payload. Left in
--                                    place; remove if confirmed
--                                    unnecessary.
-- -----------------------------------------------------------------
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Get_User_KYC_Documents_Json]
(
    @user_token VARCHAR(MAX),
    @ipaddress  VARCHAR(MAX),
    @useragent  VARCHAR(MAX)
)
AS
BEGIN
    -- SET NOCOUNT ON to prevent extra result sets from interfering
    -- with SELECT statements.
    SET NOCOUNT ON;
    -- Ensures a run-time error inside the transaction always rolls
    -- back and hands control to CATCH (pairs with TRY/CATCH below).
    SET XACT_ABORT ON;
    -- -----------------------------------------------------------
    -- Variable declarations
    -- -----------------------------------------------------------
    DECLARE @PassPhrase        VARCHAR(50)    = 'KTS';
    DECLARE @DecryptedUID      BIGINT;
    DECLARE @CountryCode       VARCHAR(100);
    DECLARE @CountryShortCode  VARCHAR(100);
    DECLARE @SocietyId         BIGINT;
    DECLARE @RoleId            BIGINT;
    DECLARE @RoleType          VARCHAR(100);
    DECLARE @DocumentsJson     NVARCHAR(MAX);
    DECLARE @Token             VARCHAR(MAX);
    DECLARE @StatusCode        INT           = 500;
    DECLARE @StatusText        VARCHAR(20)   = 'error';
    DECLARE @Success           BIT           = 0;
    DECLARE @Message           VARCHAR(200)  = 'Unexpected error.';
    -- Captured on unexpected errors for internal logging only;
    -- never returned to the caller as-is.
    DECLARE @ErrorNumber   INT;
    DECLARE @ErrorSeverity INT;
    DECLARE @ErrorState    INT;
    DECLARE @ErrorLine     INT;
    DECLARE @ErrorMessage  NVARCHAR(4000);
    -- -----------------------------------------------------------
    -- Step 1: Validate input (HTTP 400 - Bad Request)
    -- -----------------------------------------------------------
    IF (@user_token IS NULL OR DATALENGTH(@user_token) = 0)
    BEGIN
        SET @StatusCode = 400;
        SET @StatusText = 'error';
        SET @Success    = 0;
        SET @Message    = 'User token is required.';
        SELECT
            @StatusCode AS statusCode,
            @StatusText AS status,
            @Success    AS success,
            @Message    AS message,
            NULL        AS data
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
        RETURN;
    END;
    BEGIN TRY
        BEGIN TRAN;
            -- -----------------------------------------------------
            -- Step 2: Decode and decrypt the user token
            --         (HTTP 401 - Unauthorized on failure)
            -- -----------------------------------------------------
            SELECT @DecryptedUID = uid
            FROM   dbo.NIV_User_Registration_Token WITH (NOLOCK)
            WHERE  CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, session_token)) = @user_token;
            IF (@DecryptedUID IS NULL)
            BEGIN
                SET @StatusCode = 401;
                SET @StatusText = 'error';
                SET @Success    = 0;
                SET @Message    = 'Invalid or expired user token.';
                ROLLBACK TRAN;
                SELECT
                    @StatusCode AS statusCode,
                    @StatusText AS status,
                    @Success    AS success,
                    @Message    AS message,
                    NULL        AS data
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
                RETURN;
            END;
            -- -----------------------------------------------------
            -- Step 3: Resolve user / society (HTTP 404 if not found)
            -- -----------------------------------------------------
            SELECT
                @CountryCode = mobile_Country_Code,
                @SocietyId   = soc_id
            FROM dbo.Niv_Users WITH (NOLOCK)
            WHERE id = @DecryptedUID;
            IF (@SocietyId IS NULL)
            BEGIN
                SET @StatusCode = 404;
                SET @StatusText = 'error';
                SET @Success    = 0;
                SET @Message    = 'User not found.';
                ROLLBACK TRAN;
                SELECT
                    @StatusCode AS statusCode,
                    @StatusText AS status,
                    @Success    AS success,
                    @Message    AS message,
                    NULL        AS data
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
                RETURN;
            END;
            -- -----------------------------------------------------
            -- Step 4: Resolve country short code (informational)
            -- -----------------------------------------------------
            SELECT @CountryShortCode = country_short_code
            FROM dbo.Niv_Country_List WITH (NOLOCK)
            WHERE country_calling_code = @CountryCode;
            -- -----------------------------------------------------
            -- Step 5: Resolve role and validate it is an active
            --         'U' (User) role (HTTP 404 if not found)
            --
            --         NOTE: TOP (1) + ORDER BY added because a user
            --         can have more than one role row for the same
            --         society; without this the previous version
            --         picked an arbitrary row. Replace role_id DESC
            --         with a "most recently assigned" column if one
            --         exists in Niv_User_Roles.
            -- -----------------------------------------------------
            SELECT TOP (1) @RoleId = role_id
            FROM dbo.Niv_User_Roles WITH (NOLOCK)
            WHERE user_id    = @DecryptedUID
              AND society_id = @SocietyId
            ORDER BY role_id DESC;
            SELECT @RoleType = name
            FROM dbo.Niv_Roles WITH (NOLOCK)
            WHERE role_id   = @RoleId
              AND role_type = 'U'
              AND isactive  = 'A';
            IF (@RoleType IS NULL)
            BEGIN
                SET @StatusCode = 404;
                SET @StatusText = 'error';
                SET @Success    = 0;
                SET @Message    = 'Active role not found for this user.';
                ROLLBACK TRAN;
                SELECT
                    @StatusCode AS statusCode,
                    @StatusText AS status,
                    @Success    AS success,
                    @Message    AS message,
                    NULL        AS data
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
                RETURN;
            END;
            -- -----------------------------------------------------
            -- Step 6: Fetch the user's KYC documents (HTTP 200 - OK)
            -- -----------------------------------------------------
            SET @DocumentsJson = dbo.fn_Get_User_KYC_Documents_Json(@DecryptedUID);
            SET @Token = 'NIV_UR_' + CONVERT(VARCHAR(20), @DecryptedUID) + '_'
                       + FORMAT(GETDATE(), 'yyyyMMddHHmmssffffff');
            UPDATE dbo.NIV_User_Registration_Token WITH (ROWLOCK)
            SET    session_token = ENCRYPTBYPASSPHRASE(@PassPhrase, @Token),
                   current_step  = 'UKYCR',
                   updated_on    = GETDATE(),
                   expires_at    = DATEADD(DAY, 10, GETDATE()),
                   ip_address    = @ipaddress,
                   user_agent    = @useragent
            WHERE  uid = @DecryptedUID;
            SET @StatusCode = 200;
            SET @StatusText = 'success';
            SET @Success    = 1;
            SET @Message    = 'KYC details fetched successfully.';
        COMMIT TRAN;
        -- ---------------------------------------------------------
        -- Step 7: Return the final success response
        -- ---------------------------------------------------------
        SELECT
            @StatusCode                              AS statusCode,
            @StatusText                               AS status,
            @Success                                  AS success,
            @Message                                  AS message,
            @Token                                     AS session_Token,
            JSON_QUERY(ISNULL(@DocumentsJson, '[]'))  AS data
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
    END TRY
    BEGIN CATCH
        -- ---------------------------------------------------------
        -- Step 8: Handle unexpected errors (HTTP 500)
        --
        -- The real error is captured here for internal diagnostics
        -- only. If/when a logging table is added, insert
        -- @ErrorNumber/@ErrorSeverity/@ErrorState/@ErrorLine/
        -- @ErrorMessage there. The caller only ever receives a
        -- generic message, never raw engine error text.
        -- ---------------------------------------------------------
        IF (XACT_STATE()) <> 0
        BEGIN
            ROLLBACK TRAN;
        END;
        SELECT
            @ErrorNumber   = ERROR_NUMBER(),
            @ErrorSeverity = ERROR_SEVERITY(),
            @ErrorState    = ERROR_STATE(),
            @ErrorLine     = ERROR_LINE(),
            @ErrorMessage  = ERROR_MESSAGE();
        -- Example (uncomment once a logging table exists):
        -- INSERT INTO dbo.App_Error_Log
        --     (proc_name, error_number, error_severity, error_state, error_line, error_message, created_on)
        -- VALUES
        --     ('USP_Get_User_KYC_Documents_Json', @ErrorNumber, @ErrorSeverity, @ErrorState, @ErrorLine, @ErrorMessage, GETDATE());
        SET @StatusCode = 500;
        SET @StatusText = 'error';
        SET @Success    = 0;
        SET @Message    = 'An unexpected error occurred. Please try again later.';
        SELECT
            @StatusCode AS statusCode,
            @StatusText AS status,
            @Success    AS success,
            @Message    AS message,
            NULL        AS data
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
    END CATCH
END
GO
