/****** Object:  StoredProcedure [dbo].[USP_GetVisitorsByCategory]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-11-11
-- Modified:    Venkata Ramana (2026-11-11)
-- Modified:    Venkata Ramana (2026-11-11)
-- Modified:    Venkata Ramana (2026-11-18)
-- Modified:    Venkata Ramana (2026-11-19)
-- Description: Returns the active visitor categories, the active food
--              delivery companies, the active cab companies and the
--              active domestic help companies for an authenticated
--              resident. All four lists are produced by
--              dbo.fn_Get_Visitor_Categories_Json. Only the inner arrays
--              ("data", "food_delivery_companies", "cab_companies",
--              "domestic_help_companies") are passed on, so the response
--              is not wrapped twice.
--              Processing steps:
--                1. Validate mandatory inputs (token, IP address, device info).
--                2. Validate the IP address format (IPv4 / IPv6).
--                3. Validate the session (session token OR refresh token).
--                4. Confirm the user has an active residency.
--                5. Build the "data", "food_delivery_companies",
--                   "cab_companies" and "domestic_help_companies" nodes
--                   from the function response.
--                6. Return a standard JSON response envelope.
--              All work runs inside one transaction. Any unexpected error
--              is rolled back and written to dbo.Niv_Error_Log.
--
-- Parameters:  @user_token  VARCHAR(MAX)    - Session or refresh token.
--              @ipadd       VARCHAR(250)    - Client IP address (IPv4 / IPv6).
--              @dinfo       VARCHAR(250)    - Client device information.
--              @JsonOutput  NVARCHAR(MAX)   - OUTPUT. JSON response envelope.
--
-- Returns:     INT return value = HTTP status code, and @JsonOutput:
--              {
--                  "success"    : true | false,
--                  "statusCode" : 200 | 400 | 401 | 403 | 500,
--                  "message"    : "<human readable message>",
--                  "data"       : [ { "cat_id": 1, "cat_name": "..." } ],
--                  "food_delivery_companies" : [
--                      { "food_delivery_company_id": 1,
--                        "delivry_company_name": "...",
--                        "icon_image": "..." } ],
--                  "cab_companies" : [
--                      { "cab_company_id": 1,
--                        "company_name": "...",
--                        "icon_image": "..." } ],
--                  "domestic_help_companies" : [
--                      { "domestic_Help_Company_ID": 1,
--                        "Company_Name": "...",
--                        "icon_image": "..." } ],
--                  "error"      : { "code": "<MACHINE_CODE>", "field": "<input>" },
--                  "meta"       : { "traceId": "<guid>", "timestamp": "<UTC ISO-8601>" }
--              }
--
-- HTTP codes:  200 OK                    - Success (also when the list is empty)
--              400 Bad Request           - Missing / invalid IP or device info
--              401 Unauthorized          - Missing, invalid or expired token
--              403 Forbidden             - User has no active residency
--              500 Internal Server Error - Unexpected failure (logged)
--
-- Notes:       - @unit_id is used only as an authorization gate (the user must
--                have an active residency). It does not filter the result.
--              - "data", "food_delivery_companies", "cab_companies" and
--                "domestic_help_companies" are always present in the
--                response. They are empty arrays [] when no rows exist, and
--                NULL when the call fails (non-2xx).
--              - The function's own "code" (200 / 204) is not used here; the
--                SP checks the function's "status" and "count" only.
--
-- Usage:       DECLARE @json NVARCHAR(MAX), @rc INT;
--              EXEC @rc = dbo.USP_GetVisitorsByCategory
--                       @user_token = 'token', @ipadd = '192.168.1.10',
--                       @dinfo = 'Android 14', @JsonOutput = @json OUTPUT;
--              SELECT @rc AS http_status, @json AS response;
--
-- Change log:
-- ---------------------------------------------------------------------
-- Date         Author            Description
-- ---------------------------------------------------------------------
-- 2026-11-11   Venkata Ramana    Initial version.
--                                - Removed template placeholders and the
--                                  stray SELECT at the end of the procedure.
--                                - Replaced Niv_Proc_Error_Log (non-existent
--                                  columns) with dbo.Niv_Error_Log.
--                                - Added SET XACT_ABORT ON and explicit
--                                  BEGIN / COMMIT / ROLLBACK handling.
--                                - Empty result returns 200 with an empty
--                                  array instead of 404.
--                                - Standardized JSON envelope and HTTP codes.
--                                - Normalized supporting schema to BCNF.
-- 2026-11-11   Venkata Ramana    Fix: Msg 137 - restored the @DataJson
--                                declaration (added @FnJson beside it).
--                                Fix: Msg 156 - nested "error" and "meta"
--                                JSON nodes are now built into variables
--                                (@ErrorJson, @MetaJson) before the final
--                                envelope instead of inline subqueries.
--                                Data source set to
--                                fn_Get_Visitor_Categories_Json; header and
--                                messages updated accordingly.
-- 2026-11-18   Venkata Ramana    Fix: food_delivery_companies and
--                                cab_companies returned by
--                                fn_Get_Visitor_Categories_Json were not
--                                present in the SP response because only
--                                $.data was extracted.
--                                - Added @FoodJson and @CabJson variables.
--                                - Step 5 now extracts both arrays from the
--                                  function response (empty [] if missing).
--                                - CATCH block resets both nodes to NULL.
--                                - Final envelope now includes
--                                  "food_delivery_companies" and
--                                  "cab_companies".
--                                - Header (Description, Returns, Notes)
--                                  updated; corrected the procedure name in
--                                  the Usage example.
-- 2026-11-19   Venkata Ramana    - Added domestic_help_companies array
--                                  (from fn_Get_Visitor_Categories_Json).
--                                - Added @DomesticJson variable.
--                                - Step 5 extracts the array (empty [] if
--                                  missing); failure paths and CATCH block
--                                  reset it to NULL.
--                                - Final envelope now includes
--                                  "domestic_help_companies".
--                                - Header (Description, Returns, Notes)
--                                  updated.
-- ---------------------------------------------------------------------
-- =============================================
CREATE   PROCEDURE [dbo].[USP_GetVisitorsByCategory]
    @user_token  VARCHAR(MAX),
    @ipadd       VARCHAR(250),
    @dinfo       VARCHAR(250),
    @JsonOutput  NVARCHAR(MAX) OUTPUT
AS
BEGIN
    -- Prevent extra result sets and roll back automatically on run-time errors.
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    ------------------------------------------------------------------
    -- Response state
    ------------------------------------------------------------------
    DECLARE @HttpStatusCode INT              = 200;     -- Stays 200 until a check fails
    DECLARE @Message        VARCHAR(500)     = 'Visitor categories retrieved successfully.';
    DECLARE @ErrorCode      VARCHAR(50)      = NULL;    -- Machine-readable error code
    DECLARE @ErrorField     VARCHAR(50)      = NULL;    -- Input field responsible for the error
    DECLARE @DataJson       NVARCHAR(MAX)    = NULL;    -- "data" node (visitor categories)
    DECLARE @FoodJson       NVARCHAR(MAX)    = NULL;    -- "food_delivery_companies" node
    DECLARE @CabJson        NVARCHAR(MAX)    = NULL;    -- "cab_companies" node
    DECLARE @DomesticJson   NVARCHAR(MAX)    = NULL;    -- "domestic_help_companies" node
    DECLARE @FnJson         NVARCHAR(MAX)    = NULL;    -- Raw response from the category function
    DECLARE @ErrorJson      NVARCHAR(MAX)    = NULL;    -- "error" node of the response
    DECLARE @MetaJson       NVARCHAR(MAX)    = NULL;    -- "meta" node of the response
    DECLARE @TraceId        UNIQUEIDENTIFIER = NEWID(); -- Correlation id for this call
    ------------------------------------------------------------------
    -- Security / identity
    ------------------------------------------------------------------
    DECLARE @PassPhrase     VARCHAR(100)     = 'KTS';   -- TODO: move to a secure store (key vault / certificate)
    DECLARE @uid            BIGINT           = NULL;    -- User owning the validated session
    DECLARE @unit_id        BIGINT           = NULL;    -- Active unit of that user (match Niv_Residents.unit_id type)
    ------------------------------------------------------------------
    -- IP validation helpers
    ------------------------------------------------------------------
    DECLARE @IsValidIP      BIT              = 0;       -- 1 once the IP passes validation
    DECLARE @ColonCount     INT              = 0;       -- Number of ':' characters in @ipadd
    DECLARE @DblColonCount  INT              = 0;       -- Number of '::' occurrences (IPv6 compression)
    DECLARE @V6Left         VARCHAR(500);               -- IPv6 text before '::'
    DECLARE @V6Right        VARCHAR(500);               -- IPv6 text after '::'
    DECLARE @V6Pos          INT;                        -- Position of '::' in @ipadd
    ------------------------------------------------------------------
    -- Error details captured in CATCH (written to Niv_Error_Log)
    ------------------------------------------------------------------
    DECLARE @ErrNumber      INT;
    DECLARE @ErrMessage     NVARCHAR(4000);
    DECLARE @ErrLine        INT;
    -- Normalize inputs
    SET @user_token = LTRIM(RTRIM(ISNULL(@user_token, '')));
    SET @ipadd      = LTRIM(RTRIM(ISNULL(@ipadd, '')));
    SET @dinfo      = LTRIM(RTRIM(ISNULL(@dinfo, '')));
    BEGIN TRY
        BEGIN TRANSACTION;
        --------------------------------------------------------------
        -- 1. Basic input validation (first failure wins)
        --------------------------------------------------------------
        IF @user_token = ''
        BEGIN
            SET @HttpStatusCode = 401;
            SET @ErrorCode      = 'TOKEN_REQUIRED';
            SET @ErrorField     = 'user_token';
            SET @Message        = 'Authentication token is required.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'IP_REQUIRED';
            SET @ErrorField     = 'ipadd';
            SET @Message        = 'IP address is required.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'DEVICE_INFO_REQUIRED';
            SET @ErrorField     = 'dinfo';
            SET @Message        = 'Device information is required.';
        END
        ELSE IF LEN(@ipadd) > 45
        BEGIN
            -- Longest valid textual IPv6 address is 45 characters. Reject early
            -- so oversized input never reaches the string-splitting logic.
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'IP_INVALID';
            SET @ErrorField     = 'ipadd';
            SET @Message        = 'IP address is invalid.';
        END
        ELSE IF LEN(@user_token) > 4000
        BEGIN
            -- Oversized tokens can never match a stored session. Reject before
            -- any decryption work is done.
            SET @HttpStatusCode = 401;
            SET @ErrorCode      = 'TOKEN_INVALID';
            SET @ErrorField     = 'user_token';
            SET @Message        = 'Authentication token is invalid.';
        END;
        --------------------------------------------------------------
        -- 2. IP address format validation (IPv4 / IPv6)
        --------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SET @ColonCount = LEN(@ipadd) - LEN(REPLACE(@ipadd, ':', ''));
            IF @ipadd LIKE '%.%' AND @ColonCount = 0
            BEGIN
                -----------------------------------------------------------
                -- Candidate IPv4: exactly 4 octets, digits and dots only,
                -- each octet 0-255 with no leading zeros. Empty octets
                -- ("..", or a leading / trailing dot) fail the LEN = 0 test.
                -----------------------------------------------------------
                IF  (LEN(@ipadd) - LEN(REPLACE(@ipadd, '.', ''))) = 3
                AND @ipadd NOT LIKE '%[^0-9.]%'
                AND NOT EXISTS
                    (
                        SELECT 1
                        FROM   STRING_SPLIT(@ipadd, '.') AS s
                        WHERE  LEN(s.value) = 0
                           OR  LEN(s.value) > 3
                           OR  TRY_CAST(s.value AS INT) IS NULL
                           OR  TRY_CAST(s.value AS INT) > 255
                           OR  (LEN(s.value) > 1 AND LEFT(s.value, 1) = '0')
                    )
                BEGIN
                    SET @IsValidIP = 1;
                END;
            END
            ELSE IF @ColonCount >= 2 AND @ipadd NOT LIKE '%.%'
            BEGIN
                -----------------------------------------------------------
                -- Candidate IPv6: hex digits and colons only, at most one
                -- "::" compression, each group 1-4 hex characters, exactly
                -- 8 groups when uncompressed, or at most 7 explicit groups
                -- when compressed ("::" stands for one or more zero groups).
                -- Note: IPv4-mapped (::ffff:1.2.3.4) and zone-id (%eth0)
                -- formats are intentionally not accepted.
                -----------------------------------------------------------
                IF  @ipadd NOT LIKE '%[^0-9A-Fa-f:]%'
                AND @ipadd NOT LIKE '%:::%'
                BEGIN
                    SET @DblColonCount = (LEN(@ipadd) - LEN(REPLACE(@ipadd, '::', ''))) / 2;
                    IF @DblColonCount = 1
                    BEGIN
                        -- Compressed form: split into the parts left / right of "::"
                        SET @V6Pos   = CHARINDEX('::', @ipadd);
                        SET @V6Left  = LEFT(@ipadd, @V6Pos - 1);
                        SET @V6Right = SUBSTRING(@ipadd, @V6Pos + 2, LEN(@ipadd));
                        IF  @V6Left  NOT LIKE ':%' AND @V6Left  NOT LIKE '%:'
                        AND @V6Right NOT LIKE ':%' AND @V6Right NOT LIKE '%:'
                        AND (
                                  ISNULL((SELECT COUNT(*) FROM STRING_SPLIT(@V6Left,  ':') AS s WHERE s.value <> ''), 0)
                                + ISNULL((SELECT COUNT(*) FROM STRING_SPLIT(@V6Right, ':') AS s WHERE s.value <> ''), 0)
                            ) <= 7
                        AND NOT EXISTS
                            (
                                SELECT 1
                                FROM   STRING_SPLIT(@V6Left, ':') AS s
                                WHERE  s.value <> ''
                                  AND (LEN(s.value) > 4 OR s.value LIKE '%[^0-9A-Fa-f]%')
                            )
                        AND NOT EXISTS
                            (
                                SELECT 1
                                FROM   STRING_SPLIT(@V6Right, ':') AS s
                                WHERE  s.value <> ''
                                  AND (LEN(s.value) > 4 OR s.value LIKE '%[^0-9A-Fa-f]%')
                            )
                        BEGIN
                            SET @IsValidIP = 1;
                        END;
                    END
                    ELSE IF @DblColonCount = 0
                    BEGIN
                        -- Full form: exactly 8 groups of 1-4 hex characters
                        IF  @ipadd NOT LIKE ':%' AND @ipadd NOT LIKE '%:'
                        AND (SELECT COUNT(*) FROM STRING_SPLIT(@ipadd, ':')) = 8
                        AND NOT EXISTS
                            (
                                SELECT 1
                                FROM   STRING_SPLIT(@ipadd, ':') AS s
                                WHERE  LEN(s.value) = 0
                                   OR  LEN(s.value) > 4
                                   OR  s.value LIKE '%[^0-9A-Fa-f]%'
                            )
                        BEGIN
                            SET @IsValidIP = 1;
                        END;
                    END;
                    -- @DblColonCount > 1 stays invalid: more than one "::" is illegal.
                END;
            END;
            IF @IsValidIP = 0
            BEGIN
                SET @HttpStatusCode = 400;
                SET @ErrorCode      = 'IP_INVALID';
                SET @ErrorField     = 'ipadd';
                SET @Message        = 'IP address is invalid.';
            END;
        END;
        --------------------------------------------------------------
        -- 3. Session validation (session token OR refresh token)
        --    The latest-expiring active, non-expired session wins.
        --    PERFORMANCE NOTE: decrypting every row prevents index use.
        --    Consider storing a SHA2_256 hash of the token and comparing
        --    hashes instead.
        --------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @uid = us.userid
            FROM   dbo.Niv_User_Sessions AS us
            WHERE  us.isactive   = 'A'
              AND  us.expires_on > GETDATE()
              AND (
                       CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, us.session_token)) = @user_token COLLATE Latin1_General_100_BIN2
                    OR CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, us.refresh_token)) = @user_token COLLATE Latin1_General_100_BIN2
                  )
            ORDER BY us.expires_on DESC;
            IF @uid IS NULL
            BEGIN
                SET @HttpStatusCode = 401;
                SET @ErrorCode      = 'SESSION_EXPIRED';
                SET @ErrorField     = 'user_token';
                SET @Message        = 'Session expired. Please sign in again.';
            END;
        END;
        --------------------------------------------------------------
        -- 4. Resolve the user's active unit (residency / authorization)
        --------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @unit_id = r.unit_id
            FROM   dbo.Niv_Residents AS r
            WHERE  r.user_id   = @uid
              AND  r.is_active = 'A'
            ORDER BY r.unit_id;
            IF @unit_id IS NULL
            BEGIN
                SET @HttpStatusCode = 403;
                SET @ErrorCode      = 'RESIDENT_NOT_FOUND';
                SET @ErrorField     = NULL;
                SET @Message        = 'No active residency found for this user.';
            END;
        END;
        --------------------------------------------------------------
        -- 5. Build the "data", "food_delivery_companies",
        --    "cab_companies" and "domestic_help_companies" nodes from
        --    the function response.
        --    The function returns its own envelope, so only its inner
        --    arrays are passed on to avoid double wrapping.
        --------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SET @FnJson = dbo.fn_Get_Visitor_Categories_Json('A');
            IF @FnJson IS NULL
            OR ISJSON(@FnJson) = 0
            OR ISNULL(JSON_VALUE(@FnJson, '$.status'), '') <> 'success'
            BEGIN
                SET @HttpStatusCode = 500;
                SET @ErrorCode      = 'DATA_UNAVAILABLE';
                SET @ErrorField     = NULL;
                SET @Message        = 'Unable to retrieve visitor categories.';
                SET @DataJson       = NULL;
                SET @FoodJson       = NULL;
                SET @CabJson        = NULL;
                SET @DomesticJson   = NULL;
            END
            ELSE
            BEGIN
                -- Extract each inner array; a missing array becomes an empty one.
                SET @DataJson     = ISNULL(JSON_QUERY(@FnJson, '$.data'),                    N'[]');
                SET @FoodJson     = ISNULL(JSON_QUERY(@FnJson, '$.food_delivery_companies'), N'[]');
                SET @CabJson      = ISNULL(JSON_QUERY(@FnJson, '$.cab_companies'),           N'[]');
                SET @DomesticJson = ISNULL(JSON_QUERY(@FnJson, '$.domestic_help_companies'), N'[]');
                -- "count" reflects visitor categories only (see function notes).
                IF JSON_VALUE(@FnJson, '$.count') = '0'
                    SET @Message = 'No visitor categories found.';
            END;
        END;
        -- Nothing is modified by this procedure; commit simply releases the transaction.
        IF @@TRANCOUNT > 0
            COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        -- Capture error details before any other statement resets them.
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        -- Roll back any open transaction (XACT_STATE <> 0 covers doomed transactions).
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        -- Log AFTER the rollback so the log row survives. A logging failure
        -- must never hide the original error, hence the nested TRY / CATCH.
        -- The token is deliberately NOT logged.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@TraceId, OBJECT_NAME(@@PROCID), @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Swallow: logging is best-effort.
        END CATCH;
        -- Return a generic message. Internal details stay in the log.
        SET @HttpStatusCode = 500;
        SET @ErrorCode      = 'INTERNAL_ERROR';
        SET @ErrorField     = NULL;
        SET @Message        = 'An unexpected error occurred. Please try again later.';
        SET @DataJson       = NULL;
        SET @FoodJson       = NULL;
        SET @CabJson        = NULL;
        SET @DomesticJson   = NULL;
    END CATCH;
    ------------------------------------------------------------------
    -- 6. Build the standard JSON response envelope (success and failure)
    --    The nested nodes are built into variables first so that each
    --    FOR JSON clause stays a plain scalar subquery.
    ------------------------------------------------------------------
    -- "error" node: only present when a failure code was set
    IF @ErrorCode IS NOT NULL
    BEGIN
        SET @ErrorJson =
        (
            SELECT @ErrorCode  AS code,
                   @ErrorField AS field
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END;
    -- "meta" node: trace id and UTC timestamp
    SET @MetaJson =
    (
        SELECT CAST(@TraceId AS VARCHAR(36))                     AS traceId,
               CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z' AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    -- Final envelope. JSON_QUERY embeds each node as real JSON (not an
    -- escaped string); NULL nodes are emitted as null (INCLUDE_NULL_VALUES).
    SET @JsonOutput =
    (
        SELECT CAST(CASE WHEN @HttpStatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS success,
               @HttpStatusCode           AS statusCode,
               @Message                  AS message,
               JSON_QUERY(@DataJson)     AS data,
               JSON_QUERY(@FoodJson)     AS food_delivery_companies,
               JSON_QUERY(@CabJson)      AS cab_companies,
               JSON_QUERY(@DomesticJson) AS domestic_help_companies,
               JSON_QUERY(@ErrorJson)    AS error,
               JSON_QUERY(@MetaJson)     AS meta
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    -- The return value mirrors the HTTP status code for the calling layer.
    RETURN @HttpStatusCode;
END;
GO
