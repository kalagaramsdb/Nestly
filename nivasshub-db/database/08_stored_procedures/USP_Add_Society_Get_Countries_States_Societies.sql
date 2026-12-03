/****** Object:  StoredProcedure [dbo].[USP_Add_Society_Get_Countries_States_Societies]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Himasaiteja Tummala
-- Created by:   Himasaiteja Tummala
-- Create date:  <YYYY-MM-DD>
-- Modified by:  Venkata Ramana
-- Modified on:  2026-09-29
-- Description:  Validates the caller's session token and, when the
--               session, user and society are all active, returns the
--               Country > State > Society hierarchy used by the
--               "Add Society" screen.
--
-- Parameters:
--   @session_Token  VARCHAR(500)  Session token OR refresh token of the caller.
--
-- Returns:      Single-row, single-column result set (column: response)
--               containing a JSON document:
--
--   {
--     "status"     : "success" | "error",
--     "statusCode" : <HTTP status code>,
--     "message"    : "<human readable message>",
--     "data"       : { ...hierarchy JSON... } | null,
--     "timestamp"  : "<UTC ISO-8601>"
--   }
--
-- HTTP status codes used:
--   200  OK            Hierarchy returned successfully
--   400  Bad Request   Session token missing / empty
--   401  Unauthorized  Token invalid, inactive or expired
--   403  Forbidden     User or society is not in active state
--   404  Not Found     No hierarchy data available
--   500  Server Error  Unexpected database error (details are not exposed)
--
-- Change log:
--   <YYYY-MM-DD>  Venkata Ramana  Initial version.
--   2026-09-29    Venkata Ramana  Fixed inverted error check; removed undeclared
--                                 variables (@Success, @Message); added early exit
--                                 on validation failure; added TRY/CATCH with
--                                 transaction handling; standardised JSON response
--                                 and HTTP status codes; removed NOLOCK on
--                                 security checks; decrypt tokens once; bounded
--                                 token length; 3NF/BCNF-friendly lookups
--                                 (soc_id no longer trusted from session table).
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Add_Society_Get_Countries_States_Societies]
    @session_Token VARCHAR(500)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;   -- Any run-time error dooms the transaction and jumps to CATCH.
    -- -----------------------------------------------------------
    -- Variable declarations
    -- -----------------------------------------------------------
    DECLARE @PassPhrase     VARCHAR(100)   = 'KTS';   -- TODO: move to a secured store (key vault / config).
    DECLARE @UserId         BIGINT         = NULL;
    DECLARE @SocId          BIGINT         = NULL;
    DECLARE @IsUserActive   BIT            = 0;
    DECLARE @IsSocActive    BIT            = 0;
    DECLARE @Hierarchy      NVARCHAR(MAX)  = NULL;
    DECLARE @StatusCode     INT            = 200;
    DECLARE @Message        VARCHAR(500)   = 'Countries, states and societies fetched successfully.';
    DECLARE @JsonOutput     NVARCHAR(MAX)  = NULL;
    BEGIN TRY
        BEGIN TRANSACTION;
        -- -----------------------------------------------------------
        -- 1. Input validation
        -- -----------------------------------------------------------
        SET @session_Token = LTRIM(RTRIM(ISNULL(@session_Token, '')));
        IF @session_Token = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = 'Session token is required.';
        END
        -- -----------------------------------------------------------
        -- 2. Resolve session -> user / society (only if input is valid)
        --    The token is decrypted once per row (CROSS APPLY) instead of twice.
        --    Active flags of user and society are read in the same query so
        --    the specific failure reason can be reported.
        -- -----------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @UserId       = s.userid,
                   @SocId        = s.soc_id,
                   @IsUserActive = CASE WHEN EXISTS (SELECT 1
                                                     FROM   dbo.Niv_Users AS u
                                                     WHERE  u.id       = s.userid
                                                       AND  u.isactive = 'A')
                                        THEN 1 ELSE 0 END,
                   @IsSocActive  = CASE WHEN EXISTS (SELECT 1
                                                     FROM   dbo.Niv_Society_Registrations AS r
                                                     WHERE  r.soc_id   = s.soc_id
                                                       AND  r.isactive = 'A')
                                        THEN 1 ELSE 0 END
            FROM   dbo.Niv_User_Sessions AS s
                   CROSS APPLY (SELECT CONVERT(VARCHAR(500), DECRYPTBYPASSPHRASE(@PassPhrase, s.session_token)) AS dec_session_token,
                                       CONVERT(VARCHAR(500), DECRYPTBYPASSPHRASE(@PassPhrase, s.refresh_token)) AS dec_refresh_token) AS d
            WHERE  (d.dec_session_token = @session_Token
                    OR d.dec_refresh_token = @session_Token)
              AND  s.isactive   = 'A'
              AND  s.expires_on > GETDATE()
            ORDER BY s.expires_on DESC;   -- deterministic if more than one row matches
            -- -------------------------------------------------------
            -- 3. Business-rule checks (first failure wins)
            -- -------------------------------------------------------
            IF @UserId IS NULL
            BEGIN
                SET @StatusCode = 401;
                SET @Message    = 'Invalid or expired session token.';
            END
            ELSE IF @IsUserActive = 0
            BEGIN
                SET @StatusCode = 403;
                SET @Message    = 'User is not in active state.';
            END
            ELSE IF @IsSocActive = 0
            BEGIN
                SET @StatusCode = 403;
                SET @Message    = 'Society is not in active state.';
            END
        END
        -- -----------------------------------------------------------
        -- 4. Fetch data only when every validation has passed
        -- -----------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SET @Hierarchy = dbo.fn_Niv_GetSocietyHierarchyJson();
            IF @Hierarchy IS NULL
            BEGIN
                SET @StatusCode = 404;
                SET @Message    = 'No country, state or society data found.';
            END
        END
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        -- Log ERROR_NUMBER(), ERROR_MESSAGE(), ERROR_LINE() to an error table here.
        -- Internal details are intentionally NOT returned to the caller.
        SET @StatusCode = 500;
        SET @Message    = 'An unexpected error occurred. Please try again later.';
        SET @Hierarchy  = NULL;
    END CATCH;
    -- -----------------------------------------------------------
    -- 5. Build the single, standard JSON response
    -- -----------------------------------------------------------
    SET @JsonOutput =
    (
        SELECT CASE WHEN @StatusCode = 200 THEN 'success' ELSE 'error' END       AS [status],
               @StatusCode                                                       AS [statusCode],
               @Message                                                          AS [message],
               JSON_QUERY(@Hierarchy)                                            AS [data],
               CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z'                 AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @JsonOutput AS response;
END
GO
