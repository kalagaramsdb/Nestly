/****** Object:  StoredProcedure [dbo].[USP_Add_Society_Get]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Himasaiteja Tummala
-- Created:      Himasaiteja Tummala
-- Create date:  06-Oct-2026
-- Modified:     Venkata Ramana - 06-Oct-2026 - Bug fixes, TRY/CATCH, HTTP status codes, JSON envelope
-- Modified:
-- Description:  Returns the master data needed by the "Add Society" screen
--               (countries/states, societies/towers/floors/units, roles/sub-roles/categories).
--               Processing steps:
--                 1. Trim and validate the input parameters (token, IP address, device info).
--                 2. Validate the IP address format (IPv4 or IPv6).
--                 3. Validate that the token belongs to an active, unexpired session.
--                 4. Fetch the master data through dbo.fn_Niv_AddSocietyGet().
--                 5. Return a single JSON document in a standard API envelope.
--
-- Parameters:   @user_token  VARCHAR(MAX)  - Session token or refresh token of the caller.
--               @ipadd       VARCHAR(500)  - Client IP address (IPv4 or IPv6).
--               @dinfo       VARCHAR(500)  - Client device information.
--
-- Returns:      Single row, single column [Result] (NVARCHAR(MAX)) containing JSON.
--               Success (HTTP 200) - the envelope produced by dbo.fn_Niv_AddSocietyGet():
--               {
--                 "success": true, "statusCode": 200, "message": "...",
--                 "data": { "countries": [], "societies": [], "roles": [] },
--                 "errors": null, "meta": { "version": "1.0", "generatedAtUtc": "..." }
--               }
--               Failure - same envelope with "success": false, "data": null and
--               "errors": [ { "code": "UNAUTHORIZED", "message": "..." } ]
--
-- HTTP codes:   200 OK                    - Master data returned.
--               400 Bad Request           - IP address or device info missing/invalid.
--               401 Unauthorized          - Token missing, invalid or session expired.
--               500 Internal Server Error - Unexpected database error.
--
-- Notes:        * This procedure only reads data. The transaction is kept as a
--                 consistent unit of work and is rolled back on any error.
--               * Validation failures are business outcomes, not exceptions, so they
--                 do not raise errors; they are reported in the JSON response.
--               * Internal error details are never returned to the caller.
--
-- Usage:        EXEC dbo.USP_Add_Society_Get
--                   @user_token = 'token', @ipadd = '192.168.1.10', @dinfo = 'Chrome/Windows';
--
-- Change Log
-- ---------------------------------------------------------------------------
-- Ver   Date         Author           Description
-- ---------------------------------------------------------------------------
-- 1.0   --           Venkata Ramana   Initial version.
-- 1.1   06-Oct-2026  Venkata Ramana   - Renamed USP_Add_Sciety_Get to USP_Add_Society_Get (spelling).
--                                     - FIX: session check used "expires_on <= GETDATE()", which
--                                       rejected valid sessions. Now "expires_on > GETDATE()".
--                                     - FIX: session check ran even after an earlier validation
--                                       failure and overwrote its error. It is now skipped.
--                                     - FIX: called non-existent dbo.fn_GetCountriesStatesSocieties_JSON.
--                                       Now calls dbo.fn_Niv_AddSocietyGet().
--                                     - FIX: procedure never returned anything. It now returns JSON.
--                                     - FIX: IPv6 check accepted a leading/trailing single colon
--                                       beside "::" (e.g. ":1::2", "1::2:").
--                                     - FIX: @PassPhrase was declared but the literal 'KTS' was used.
--                                     - Removed unused variables (@uid, @soc_id, @user_id,
--                                       @email_verified, @mobile_verified, @user_status).
--                                     - Replaced custom codes with HTTP codes (400/401/500).
--                                     - Added TRY/CATCH, BEGIN/COMMIT/ROLLBACK TRANSACTION, XACT_ABORT.
--                                     - Standard JSON envelope for success and error responses.
--                                     - Removed redundant IPv4 checks (covered by the octet check).
--                                     - Added dbo schema prefix; CREATE OR ALTER.
-- ---------------------------------------------------------------------------
-- Known issues / TODO
--   1. A refresh token is accepted as a valid credential here. Refresh tokens should
--      normally be accepted only by the token-refresh endpoint.
--   2. Both token columns are decrypted for every active session (full scan). Store a
--      hash of the token in an indexed column to make this lookup scalable.
--   3. The passphrase is hard-coded. Move it to a secure store.
--   4. Log ERROR_NUMBER()/ERROR_MESSAGE() in the CATCH block to an error-log table.
--   5. IPv4-mapped IPv6 (::ffff:1.2.3.4) and zone IDs (fe80::1%eth0) are not supported.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Add_Society_Get]
    @user_token VARCHAR(MAX),
    @ipadd      VARCHAR(500),
    @dinfo      VARCHAR(500)
AS
BEGIN
    SET NOCOUNT ON;     -- Prevent extra result sets from interfering with the SELECT
    SET XACT_ABORT ON;  -- Roll back the whole transaction on a run-time error
    /* ------------------------------------------------------------------
       Input normalisation
       ------------------------------------------------------------------ */
    SET @user_token = LTRIM(RTRIM(ISNULL(@user_token, '')));
    SET @ipadd      = LTRIM(RTRIM(ISNULL(@ipadd, '')));
    SET @dinfo      = LTRIM(RTRIM(ISNULL(@dinfo, '')));
    /* ------------------------------------------------------------------
       Local variables
       ------------------------------------------------------------------ */
    DECLARE @HttpStatusCode INT           = 200;      -- 200 = OK until a check fails
    DECLARE @Message        VARCHAR(500)  = 'Master data retrieved successfully.';
    DECLARE @ErrorCode      VARCHAR(50)   = NULL;     -- Machine-readable error code
    DECLARE @PassPhrase     VARCHAR(100)  = 'KTS';    -- TODO: move to a secure store
    DECLARE @JsonOutput     NVARCHAR(MAX) = NULL;
    -- IP validation helpers
    DECLARE @IsValidIP      BIT           = 0;
    DECLARE @ColonCount     INT           = LEN(@ipadd) - LEN(REPLACE(@ipadd, ':', ''));
    DECLARE @DblColonCount  INT;
    DECLARE @V6Left         VARCHAR(500);
    DECLARE @V6Right        VARCHAR(500);
    DECLARE @V6Pos          INT;
    BEGIN TRY
        BEGIN TRANSACTION;
        /* --------------------------------------------------------------
           Step 1: Mandatory input checks
           -------------------------------------------------------------- */
        IF @user_token = ''
        BEGIN
            SET @HttpStatusCode = 401;
            SET @Message        = 'Authentication token is required.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @Message        = 'IP address is required.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @Message        = 'Device information is required.';
        END
        /* --------------------------------------------------------------
           Step 2: IP address format validation (IPv4 / IPv6)
           -------------------------------------------------------------- */
        IF @HttpStatusCode = 200
        BEGIN
            IF @ipadd LIKE '%.%' AND @ColonCount = 0
            BEGIN
                -----------------------------------------------------------
                -- Candidate IPv4: exactly 4 octets, digits and dots only,
                -- each octet 0-255 with no leading zeros. Empty octets
                -- (".." or leading/trailing dot) fail the LEN = 0 test.
                -----------------------------------------------------------
                IF (LEN(@ipadd) - LEN(REPLACE(@ipadd, '.', ''))) = 3
                   AND @ipadd NOT LIKE '%[^0-9.]%'
                   AND NOT EXISTS (
                          SELECT 1
                          FROM STRING_SPLIT(@ipadd, '.') AS s
                          WHERE LEN(s.value) = 0
                             OR LEN(s.value) > 3
                             OR TRY_CAST(s.value AS INT) IS NULL
                             OR TRY_CAST(s.value AS INT) > 255
                             OR (LEN(s.value) > 1 AND LEFT(s.value, 1) = '0')
                      )
                BEGIN
                    SET @IsValidIP = 1;
                END
            END
            ELSE IF @ColonCount >= 2 AND @ipadd NOT LIKE '%.%'
            BEGIN
                -----------------------------------------------------------
                -- Candidate IPv6: hex digits and colons only, at most one
                -- "::" compression, each group 1-4 hex characters, exactly
                -- 8 groups when uncompressed, or at most 7 explicit groups
                -- when compressed ("::" stands for one or more zero groups).
                -----------------------------------------------------------
                IF @ipadd NOT LIKE '%[^0-9A-Fa-f:]%'
                   AND @ipadd NOT LIKE '%:::%'
                BEGIN
                    SET @DblColonCount = (LEN(@ipadd) - LEN(REPLACE(@ipadd, '::', ''))) / 2;
                    IF @DblColonCount = 1
                    BEGIN
                        SET @V6Pos   = CHARINDEX('::', @ipadd);
                        SET @V6Left  = LEFT(@ipadd, @V6Pos - 1);
                        SET @V6Right = SUBSTRING(@ipadd, @V6Pos + 2, LEN(@ipadd));
                        IF  @V6Left  NOT LIKE ':%' AND @V6Left  NOT LIKE '%:'
                        AND @V6Right NOT LIKE ':%' AND @V6Right NOT LIKE '%:'
                        AND (
                                 ISNULL((SELECT COUNT(*) FROM STRING_SPLIT(@V6Left,  ':') AS s WHERE s.value <> ''), 0)
                               + ISNULL((SELECT COUNT(*) FROM STRING_SPLIT(@V6Right, ':') AS s WHERE s.value <> ''), 0)
                            ) <= 7
                        AND NOT EXISTS (
                                SELECT 1
                                FROM STRING_SPLIT(@V6Left, ':') AS s
                                WHERE s.value <> ''
                                  AND (LEN(s.value) > 4 OR s.value LIKE '%[^0-9A-Fa-f]%')
                            )
                        AND NOT EXISTS (
                                SELECT 1
                                FROM STRING_SPLIT(@V6Right, ':') AS s
                                WHERE s.value <> ''
                                  AND (LEN(s.value) > 4 OR s.value LIKE '%[^0-9A-Fa-f]%')
                            )
                        BEGIN
                            SET @IsValidIP = 1;
                        END
                    END
                    ELSE IF @DblColonCount = 0
                    BEGIN
                        IF @ipadd NOT LIKE ':%' AND @ipadd NOT LIKE '%:'
                           AND (SELECT COUNT(*) FROM STRING_SPLIT(@ipadd, ':')) = 8
                           AND NOT EXISTS (
                                  SELECT 1
                                  FROM STRING_SPLIT(@ipadd, ':') AS s
                                  WHERE LEN(s.value) = 0
                                     OR LEN(s.value) > 4
                                     OR s.value LIKE '%[^0-9A-Fa-f]%'
                               )
                        BEGIN
                            SET @IsValidIP = 1;
                        END
                    END
                    -- @DblColonCount > 1 stays invalid: more than one "::" is illegal.
                END
            END
            IF @IsValidIP = 0
            BEGIN
                SET @HttpStatusCode = 400;
                SET @Message        = 'IP address is invalid.';
            END
        END
        /* --------------------------------------------------------------
           Step 3: Session validation (only if no earlier check failed)
           The token must match the session token or refresh token of an
           active session that has not expired.
           -------------------------------------------------------------- */
        IF @HttpStatusCode = 200
        BEGIN
            IF NOT EXISTS (
                   SELECT 1
                   FROM dbo.Niv_User_Sessions WITH (NOLOCK)
                   WHERE isactive   = 'A'
                     AND expires_on > GETDATE()
                     AND (
                              CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, session_token)) = @user_token
                           OR CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, refresh_token)) = @user_token
                         )
               )
            BEGIN
                SET @HttpStatusCode = 401;
                SET @Message        = 'Session expired. Please sign in again.';
            END
        END
        /* --------------------------------------------------------------
           Step 4: Fetch the master data
           -------------------------------------------------------------- */
        IF @HttpStatusCode = 200
        BEGIN
            SET @JsonOutput = dbo.fn_Niv_AddSocietyGet();
            IF @JsonOutput IS NULL
            BEGIN
                SET @HttpStatusCode = 500;
                SET @Message        = 'Unable to retrieve master data.';
            END
        END
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0
        BEGIN
            ROLLBACK TRANSACTION;
        END
        -- TODO: log ERROR_NUMBER(), ERROR_MESSAGE(), ERROR_LINE() to an error-log table.
        SET @HttpStatusCode = 500;
        SET @Message        = 'An unexpected error occurred. Please try again later.';
        SET @JsonOutput     = NULL;
    END CATCH
    /* ------------------------------------------------------------------
       Step 5: Build and return the JSON response
       Success: return the envelope produced by the function as-is.
       Failure: build an error envelope with the same structure.
       ------------------------------------------------------------------ */
    IF @HttpStatusCode <> 200
    BEGIN
        SET @ErrorCode =
            CASE @HttpStatusCode
                WHEN 400 THEN 'BAD_REQUEST'
                WHEN 401 THEN 'UNAUTHORIZED'
                ELSE          'INTERNAL_SERVER_ERROR'
            END;
        SET @JsonOutput =
        (
            SELECT
                CAST(0 AS BIT)                AS success,
                @HttpStatusCode               AS statusCode,
                @Message                      AS message,
                CAST(NULL AS NVARCHAR(MAX))   AS data,
                JSON_QUERY((
                    SELECT
                        @ErrorCode AS code,
                        @Message   AS message
                    FOR JSON PATH
                ))                            AS errors,
                N'1.0'                        AS [meta.version],
                SYSUTCDATETIME()              AS [meta.generatedAtUtc]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    SELECT @JsonOutput AS Result;
END
GO
