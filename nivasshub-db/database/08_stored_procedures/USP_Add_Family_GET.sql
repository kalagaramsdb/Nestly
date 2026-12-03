/****** Object:  StoredProcedure [dbo].[USP_Add_Family_GET]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkatesh Battina
-- Created:     Venkatesh Battina
-- Create date: 21-10-2026
-- Modified:    Venkata Ramana
-- Modified:    Venkata Ramana
-- Description: Validates the caller (token, IP address, device info),
--              resolves the active session and the resident's active
--              unit, then returns the family-relation master data
--              (relations grouped by category) for the "Add Family"
--              screen. The response always follows one standard JSON
--              envelope, for both success and failure.
--
-- Parameters:  @user_token  - Session or refresh token issued at sign-in.
--              @ipadd       - Caller IPv4 / IPv6 address (max 45 chars).
--              @dinfo       - Caller device information.
--              @JsonOutput  - OUTPUT. Standard JSON response envelope.
--
-- Returns:     @JsonOutput (NVARCHAR(MAX)) in the format:
--              {
--                "success"   : true | false,
--                "statusCode": 200 | 400 | 401 | 403 | 404 | 500,
--                "message"   : "Human readable message",
--                "data"      : { "unitId": 1,
--                                "categories": [ { "categoryId": 1,
--                                  "categoryName": "...",
--                                  "relations": [ { "relationId": 1,
--                                                   "relationName": "..." } ] } ] }
--                              | null,
--                "error"     : { "code": "...", "field": "..." } | null,
--                "meta"      : { "requestId": "GUID",
--                                "timestamp": "UTC ISO-8601" }
--              }
--
-- HTTP status codes used:
--              200 OK              - Data returned.
--              400 Bad Request     - Missing / malformed ipadd or dinfo.
--              401 Unauthorized    - Token missing, invalid or session expired.
--              403 Forbidden       - User has no active residency.
--              404 Not Found       - No active relation master data exists.
--              500 Internal Server - Unexpected database error (logged).
--
-- Change log:
--   20-10-2026  Venkata Ramana  Initial version.
--   21-10-2026  Venkata Ramana  Rewritten: fixed invalid FOR JSON / template syntax,
--                   standard JSON envelope, TRY/CATCH with transaction,
--                   error logging, BCNF lookup tables, corrected
--                   status codes and spelling.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Add_Family_GET]
    @user_token  VARCHAR(MAX),
    @ipadd       VARCHAR(250),
    @dinfo       VARCHAR(250),
    @JsonOutput  NVARCHAR(MAX) OUTPUT
AS
BEGIN
    -- Suppress "rows affected" messages so they cannot interfere with the caller.
    SET NOCOUNT ON;
    -- Any run-time error automatically dooms the transaction (handled in CATCH).
    SET XACT_ABORT ON;
    ------------------------------------------------------------------
    -- 1. Variable declarations
    ------------------------------------------------------------------
    -- Response values
    DECLARE @HttpStatusCode INT              = 200;     -- Stays 200 until a check fails
    DECLARE @Message        VARCHAR(500)     = 'Family relations retrieved successfully.';
    DECLARE @ErrorCode      VARCHAR(50)      = NULL;    -- Machine-readable error code
    DECLARE @ErrorField     VARCHAR(50)      = NULL;    -- Input field responsible for the error
    DECLARE @DataJson       NVARCHAR(MAX)    = NULL;    -- "data" node of the response
    DECLARE @RequestId      UNIQUEIDENTIFIER = NEWID(); -- Correlation id for this call
    -- Security / identity
    DECLARE @PassPhrase     VARCHAR(100)     = 'KTS';   -- TODO: move to a secure store (key vault / certificate)
    DECLARE @uid            BIGINT           = NULL;    -- User owning the validated session
    DECLARE @unit_id        BIGINT           = NULL;    -- Active unit of that user (match Niv_Residents.unit_id type)
    -- IP validation helpers
    DECLARE @IsValidIP      BIT              = 0;       -- 1 once the IP passes validation
    DECLARE @ColonCount     INT              = 0;       -- Number of ':' characters in @ipadd
    DECLARE @DblColonCount  INT              = 0;       -- Number of '::' occurrences (IPv6 compression)
    DECLARE @V6Left         VARCHAR(500);               -- IPv6 text before '::'
    DECLARE @V6Right        VARCHAR(500);               -- IPv6 text after '::'
    DECLARE @V6Pos          INT;                        -- Position of '::' in @ipadd
    -- Error details captured in CATCH (written to Niv_Proc_Error_Log)
    DECLARE @ErrNumber      INT;
    DECLARE @ErrMessage     NVARCHAR(4000);
    DECLARE @ErrLine        INT;
    ------------------------------------------------------------------
    -- 2. Normalize inputs (trim, convert NULL to empty string)
    ------------------------------------------------------------------
    SET @user_token = LTRIM(RTRIM(ISNULL(@user_token, '')));
    SET @ipadd      = LTRIM(RTRIM(ISNULL(@ipadd, '')));
    SET @dinfo      = LTRIM(RTRIM(ISNULL(@dinfo, '')));
    BEGIN TRY
        BEGIN TRANSACTION;
        --------------------------------------------------------------
        -- 3. Basic input validation (first failure wins)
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
            -- Longest valid textual IPv6 address is 45 characters; reject early
            -- so oversized input never reaches the string-splitting logic.
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'IP_INVALID';
            SET @ErrorField     = 'ipadd';
            SET @Message        = 'IP address is invalid.';
        END
        ELSE IF LEN(@user_token) > 4000
        BEGIN
            -- Oversized tokens can never match a stored session; reject before
            -- any decryption work is done.
            SET @HttpStatusCode = 401;
            SET @ErrorCode      = 'TOKEN_INVALID';
            SET @ErrorField     = 'user_token';
            SET @Message        = 'Authentication token is invalid.';
        END
        --------------------------------------------------------------
        -- 4. IP address format validation (IPv4 / IPv6)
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
                AND NOT EXISTS (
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
                END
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
                        AND NOT EXISTS (
                                SELECT 1
                                FROM   STRING_SPLIT(@V6Left, ':') AS s
                                WHERE  s.value <> ''
                                  AND (LEN(s.value) > 4 OR s.value LIKE '%[^0-9A-Fa-f]%')
                            )
                        AND NOT EXISTS (
                                SELECT 1
                                FROM   STRING_SPLIT(@V6Right, ':') AS s
                                WHERE  s.value <> ''
                                  AND (LEN(s.value) > 4 OR s.value LIKE '%[^0-9A-Fa-f]%')
                            )
                        BEGIN
                            SET @IsValidIP = 1;
                        END
                    END
                    ELSE IF @DblColonCount = 0
                    BEGIN
                        -- Full form: exactly 8 groups of 1-4 hex characters
                        IF  @ipadd NOT LIKE ':%' AND @ipadd NOT LIKE '%:'
                        AND (SELECT COUNT(*) FROM STRING_SPLIT(@ipadd, ':')) = 8
                        AND NOT EXISTS (
                                SELECT 1
                                FROM   STRING_SPLIT(@ipadd, ':') AS s
                                WHERE  LEN(s.value) = 0
                                   OR  LEN(s.value) > 4
                                   OR  s.value LIKE '%[^0-9A-Fa-f]%'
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
                SET @ErrorCode      = 'IP_INVALID';
                SET @ErrorField     = 'ipadd';
                SET @Message        = 'IP address is invalid.';
            END
        END
        --------------------------------------------------------------
        -- 5. Session validation (session token OR refresh token)
        --    Latest-expiring active, non-expired session wins.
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
            END
        END
        --------------------------------------------------------------
        -- 6. Resolve the user's active unit (residency)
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
            END
        END
        --------------------------------------------------------------
        -- 7. Build the "data" node: relations grouped by category
        --    (replaces the invalid "SELECT usp_NIV_GetRelationsByCategory
        --     FOR JSON PATH" statement).
        --------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            IF NOT EXISTS (
                    SELECT 1
                    FROM   dbo.Niv_Relations           AS r
                    INNER JOIN dbo.Niv_Relation_Categories AS c
                            ON c.category_id = r.category_id
                    WHERE  r.is_active = 'A'
                      AND  c.is_active = 'A'
                )
            BEGIN
                SET @HttpStatusCode = 404;
                SET @ErrorCode      = 'RELATIONS_NOT_FOUND';
                SET @ErrorField     = NULL;
                SET @Message        = 'No family relation master data is available.';
            END
            ELSE
            BEGIN
                SET @DataJson = (
                    SELECT @unit_id AS unitId,
                           JSON_QUERY((
                               SELECT c.category_id   AS categoryId,
                                      c.category_name AS categoryName,
                                      JSON_QUERY((
                                          SELECT r.relation_id   AS relationId,
                                                 r.relation_name AS relationName
                                          FROM   dbo.Niv_Relations AS r
                                          WHERE  r.category_id = c.category_id
                                            AND  r.is_active   = 'A'
                                          ORDER BY r.relation_name
                                          FOR JSON PATH
                                      )) AS relations
                               FROM   dbo.Niv_Relation_Categories AS c
                               WHERE  c.is_active = 'A'
                                 AND  EXISTS (
                                          SELECT 1
                                          FROM   dbo.Niv_Relations AS x
                                          WHERE  x.category_id = c.category_id
                                            AND  x.is_active   = 'A'
                                      )
                               ORDER BY c.category_name
                               FOR JSON PATH
                           )) AS categories
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                );
                IF @DataJson IS NULL OR ISJSON(@DataJson) = 0
                BEGIN
                    SET @HttpStatusCode = 500;
                    SET @ErrorCode      = 'DATA_UNAVAILABLE';
                    SET @ErrorField     = NULL;
                    SET @Message        = 'Unable to retrieve family relations.';
                    SET @DataJson       = NULL;
                END
            END
        END
        -- Nothing is modified by this procedure; commit releases the transaction.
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
        -- Log AFTER rollback so the log row survives. A logging failure must
        -- never hide the original error, hence the nested TRY/CATCH.
        -- The token is deliberately NOT logged.
        BEGIN TRY
            INSERT INTO dbo.Niv_Proc_Error_Log
                   (request_id, procedure_name, error_number, error_message,
                    error_line, user_id, ip_address, device_info)
            VALUES (@RequestId, OBJECT_NAME(@@PROCID), @ErrNumber, @ErrMessage,
                    @ErrLine, @uid, LEFT(@ipadd, 45), @dinfo);
        END TRY
        BEGIN CATCH
            -- Swallow: logging is best-effort.
        END CATCH;
        -- Return a generic message; internal details stay in the log.
        SET @HttpStatusCode = 500;
        SET @ErrorCode      = 'INTERNAL_ERROR';
        SET @ErrorField     = NULL;
        SET @Message        = 'An unexpected error occurred. Please try again later.';
        SET @DataJson       = NULL;
    END CATCH;
    ------------------------------------------------------------------
    -- 8. Build the standard JSON response envelope (success and failure)
    ------------------------------------------------------------------
    SET @JsonOutput = (
        SELECT CAST(CASE WHEN @HttpStatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS success,
               @HttpStatusCode                                                              AS statusCode,
               @Message                                                                     AS message,
               JSON_QUERY(@DataJson)                                                        AS data,
               CASE
                   WHEN @ErrorCode IS NULL THEN NULL
                   ELSE JSON_QUERY((
                            SELECT @ErrorCode  AS code,
                                   @ErrorField AS field
                            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                        ))
               END                                                                          AS error,
               JSON_QUERY((
                   SELECT CAST(@RequestId AS VARCHAR(36))                         AS requestId,
                          CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z'       AS [timestamp]
                   FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
               ))                                                                           AS meta
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
END
GO
