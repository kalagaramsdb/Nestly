/****** Object:  StoredProcedure [dbo].[USP_Admin_Profile_Get]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
/* =====================================================================================
   Procedure:    USP_Admin_Profile_Get
   Author:       Venkatesh Battina
   Created     : Venkata Ramana
   Create Date:  2026-08-14
   Description:  Validates an admin session token, resolves the underlying
                 user, and returns that user's profile as a single JSON
                 envelope. Read-only - no data is modified.
   Response contract (single result set, single JSON object):
   {
       "Status"  : <int>,     -- HTTP-style status code
       "Message" : <string>,  -- Human readable status message
       "Data"    : { ... }    -- Profile object, present ONLY when Status = 200
   }
   HTTP-style status codes used:
       200 - OK                    : Profile fetched successfully, Data populated
       400 - Bad Request           : @session_token missing/empty
       401 - Unauthorized          : Session token invalid or expired
       403 - Forbidden             : Resolved admin user exists but is inactive
       404 - Not Found             : Admin account not found, OR no active
                                      profile found for the resolved user
       500 - Internal Server Error : Unexpected error (see CATCH block)
   Modified History:
     2026-08-14  Venkata Ramana
         - Documented response contract and status codes above (no logic
           change).
         - Confirmed proc is read-only; the BEGIN TRAN/COMMIT/ROLLBACK
           wrapper is kept intentionally so the error-handling pattern
           stays consistent with write-capable procedures and this proc
           can absorb future auditing/logging DML without a rewrite.
     2026-08-17  Venkata Ramana
         - Steps 2 & 3 (session -> admin_user_id, then admin_user_id ->
           user_id/is_active) replaced with a single call to the shared
           dbo.fn_ValidateAdminSession() function. This is the same
           session/role resolver used by
           USP_Admin_Get_Subscription_Plans_Countries_States, so this
           proc no longer carries its own copy of that lookup - one
           source of truth for "is this session valid, and who does it
           belong to."
         - @CurrentDateTime is computed once via GETDATE() in THIS proc
           and passed into the function as a parameter. GETDATE() cannot
           be called from inside a SQL Server function body (raises
           Msg 443: "Invalid use of a side-effecting operator 'GETDATE'
           within a function"), so the function requires the caller to
           supply the current time explicitly.
         - Status code 403 narrowed to mean specifically "admin account
           exists but is inactive"; "admin account not found at all" now
           correctly reports 404 (previously both cases were folded into
           a single 403). This matches the HTTP-code table already
           documented above, which lists 404 as a valid outcome.
         - Flagged (not fixed, left for a follow-up change), still true
           of the underlying function:
             * Session lookup calls DecryptByPassPhrase() against
               session_token on every row of Niv_Admin_Sessions to compare
               against @session_token - this cannot use an index and gets
               slower as the table grows. Recommended fix: store
               HASHBYTES('SHA2_256', @session_token) in an indexed column
               and look up by hash first. Requires a schema change plus a
               change to how tokens are written, so left out of this pass.
             * WITH (NOLOCK) is used throughout to avoid blocking on
               concurrent writes, which trades consistency for
               concurrency - it can read uncommitted/in-flight/rolled-back
               data, a meaningful risk on auth/session tables. Consider
               READ COMMITTED SNAPSHOT at the database level instead.
             * CATCH block currently swallows ERROR_NUMBER()/
               ERROR_MESSAGE()/ERROR_LINE() rather than logging them. In
               production this should write to a logging table so 500s are
               diagnosable without reproducing them.
   ===================================================================================== */
CREATE PROCEDURE [dbo].[USP_Admin_Profile_Get]
    @session_token VARCHAR(MAX)
AS
BEGIN
    -- Prevent extra "rows affected" result sets from interfering with the
    -- caller's ability to read the single JSON result set below.
    SET NOCOUNT ON;
    -- Ensures that if a runtime error occurs inside an active transaction,
    -- SQL Server automatically rolls it back instead of leaving it open/doomed.
    SET XACT_ABORT ON;
    -- -----------------------------------------------------------------------
    -- Working variables
    -- -----------------------------------------------------------------------
    DECLARE @ErrorMsg          VARCHAR(500)   = NULL;   -- Response message
    DECLARE @ErrorCode         INT            = NULL;   -- HTTP-style response status
    DECLARE @PassPhrase        VARCHAR(100)   = 'KTS';  -- Single source of truth for the decrypt passphrase
    DECLARE @CurrentDateTime   DATETIME       = GETDATE(); -- computed ONCE here; GETDATE() is illegal
                                                             -- inside fn_ValidateAdminSession's body, so
                                                             -- it must be supplied by the caller.
    DECLARE @admin_id    BIGINT         = 0;       -- Resolved admin_user_id from session
    DECLARE @uid         BIGINT         = NULL;    -- Resolved user_id (kept numeric end-to-end, no unnecessary casting)
    DECLARE @RoleName    VARCHAR(50)    = NULL;    -- Not used for authorization here, kept only because
                                                     -- fn_ValidateAdminSession returns it - no SA gate on this proc
    DECLARE @ProfileJson NVARCHAR(MAX)  = NULL;    -- Holds the profile row pre-serialized as JSON
    BEGIN TRY
        -- Normalize input up front.
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        BEGIN TRAN;
            -- -----------------------------------------------------------
            -- Step 1: Basic input validation
            -- -----------------------------------------------------------
            IF @session_token = ''
            BEGIN
                SET @ErrorCode = 400;
                SET @ErrorMsg  = 'Session token is required.';
            END
            -- -----------------------------------------------------------
            -- Step 2: Resolve and validate the session, admin, and user in
            -- one call to the shared resolver. Replaces the two separate
            -- inline lookups this proc used to carry (session -> admin_id,
            -- then admin_id -> user_id/is_active).
            -- -----------------------------------------------------------
            IF @ErrorCode IS NULL
            BEGIN
                SELECT TOP (1)
                       @admin_id  = v.AdminUserId,
                       @uid       = v.UserId,
                       @RoleName  = v.RoleName,
                       @ErrorCode = v.ErrorCode,
                       @ErrorMsg  = v.ErrorMsg
                FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDateTime) AS v;
            END
            -- -----------------------------------------------------------
            -- Step 3: Fetch the profile — only runs once session + admin
            --         checks passed (@ErrorCode = 200 from the function).
            --         Result is captured as JSON so it can be embedded directly
            --         into the final response envelope (avoids a 2nd result set).
            -- -----------------------------------------------------------
            IF @ErrorCode = 200
            BEGIN
                SELECT @ProfileJson = (
                    SELECT
                        user_id,
                        name,
                        CASE
                            WHEN CONVERT(VARCHAR(MAX), profile_pic_url) = 'N.A.' THEN 'NA'
                            ELSE CONVERT(VARCHAR(MAX), profile_pic_url)
                        END AS Profile_Picture,
                        CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, email))         AS Email,
                        CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, mobile_number)) AS Mobile_Number,
                        mobile_Country_Code
                    FROM   Niv_Users WITH (NOLOCK)
                    WHERE  id = @uid
                      AND  isactive = 'A'
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                );
                IF @ProfileJson IS NULL
                BEGIN
                    SET @ErrorCode = 404;
                    SET @ErrorMsg  = 'Profile not found.';
                END
                ELSE
                BEGIN
                    SET @ErrorCode = 200;
                    SET @ErrorMsg  = 'Profile fetched successfully.';
                END
            END
        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRAN;
        SET @ErrorCode   = 500;
        SET @ErrorMsg    = 'An unexpected error occurred while fetching the profile.';
        SET @ProfileJson = NULL;
        -- Optional: surface diagnostics to server logs without leaking them to the caller.
        -- SELECT ERROR_NUMBER() AS ErrorNumber, ERROR_MESSAGE() AS ErrorMessage, ERROR_LINE() AS ErrorLine;
    END CATCH
    -- -----------------------------------------------------------------------
    -- Final unified response: one result set, one JSON object.
    -- "Data" is populated only on 200; JSON_QUERY(NULL) renders as JSON null
    -- for every non-200 status, so the shape of the envelope never changes.
    -- -----------------------------------------------------------------------
    SELECT (
        SELECT
            @ErrorCode                  AS Status,
            @ErrorMsg                   AS Message,
            JSON_QUERY(@ProfileJson)    AS Data
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    ) AS Result;
END
GO
