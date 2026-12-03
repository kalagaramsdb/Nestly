/****** Object:  StoredProcedure [dbo].[USP_Add_Pet_GET]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkatesh Battina
-- Created:     Venkatesh Battina
-- Create date: 2026-10-21
-- Modified:    Venkata Ramana - 22-Oct-2026 - Code review, bug fixes, standard JSON response (see Change log)
-- Modified:    22-Oct-2026
-- Description: Validates the caller (token, IP address, device info), resolves the
--              user's active session and active residency (unit), and returns the
--              reference data needed by the "Add Pet" screen as a JSON document.
--              The procedure is READ-ONLY: it never modifies business data. The only
--              write it can perform is a best-effort row in Niv_Proc_Error_Log when an
--              unexpected error occurs.
--
-- Parameters:
--              @user_token  VARCHAR(MAX)  - Session token OR refresh token issued at sign-in.
--              @ipadd       VARCHAR(250)  - Client IPv4 / IPv6 address (max 45 characters accepted).
--              @dinfo       VARCHAR(250)  - Client device information (logged on error only).
--
-- Returns:     ONE result set, ONE column (ResponseJson), ONE row, containing the
--              standard response envelope:
--
--              {
--                "success"     : true | false,         -- true only for 2xx
--                "status_code" : 200,                  -- plain HTTP status code
--                "message"     : "Human readable text",
--                "data"        : { ... } | null,       -- payload (null on failure)
--                "error"       : {                     -- null on success
--                                  "code"  : "MACHINE_READABLE_CODE",
--                                  "field" : "input_field_name" | null
--                                } | null,
--                "meta"        : {
--                                  "request_id" : "GUID",         -- correlation id (also stored in error log)
--                                  "timestamp"  : "ISO-8601 UTC"
--                                }
--              }
--
-- HTTP status codes used:
--              200 OK                     - Request succeeded.
--              400 Bad Request            - Missing / malformed input (IP, device info).
--              401 Unauthorized           - Token missing, invalid, or session expired.
--              403 Forbidden              - Valid user, but no active residency.
--              500 Internal Server Error  - Unexpected failure (details only in error log).
--
-- Error codes:
--              TOKEN_REQUIRED, TOKEN_INVALID, SESSION_EXPIRED,
--              IP_REQUIRED, IP_INVALID, DEVICE_INFO_REQUIRED,
--              RESIDENT_NOT_FOUND, INTERNAL_ERROR
--
-- Change log:
--              Date         Author           Description
--              -----------  ---------------  ---------------------------------------------------------
--              22-Oct-2026  Venkata Ramana   1. FIXED: procedure never returned a result set - the
--                                               response is now built once and returned with SELECT.
--                                            2. FIXED: @DataJson was declared but never populated
--                                               (data was written to @JsonOutput). Single variable
--                                               @DataJson is now used end to end.
--                                            3. FIXED: success message said "Family relations
--                                               retrieved successfully" (copy/paste text) - replaced
--                                               with a neutral, accurate message.
--                                            4. FIXED: the "data" node is now embedded with JSON_QUERY
--                                               so it is not escaped as a string; invalid JSON from
--                                               the data function is trapped (ISJSON).
--                                            5. FIXED: transaction is only started / committed when
--                                               this procedure owns it (@@TRANCOUNT check), so it is
--                                               safe to call from inside a caller's transaction.
--                                            6. ADDED: SET XACT_ABORT ON for reliable rollback.
--                                            7. ADDED: standard response envelope (success, status_code,
--                                               message, data, error, meta) with request id + UTC
--                                               timestamp.
--                                            8. CHANGED: single exit point - response is built in one
--                                               place after TRY/CATCH instead of being scattered.
--                                            9. CHANGED: section numbering corrected (started at 3).
--                                           10. CHANGED: CREATE PROCEDURE -> CREATE OR ALTER so the
--                                               script can be re-run safely.
--                                           11. CHANGED: HTTP codes reviewed (400 / 401 / 403 / 500).
--                                           12. CLEANUP: consistent naming, 4-space indentation, no
--                                               tabs, spelling corrected, detailed comments added.
--                                           13. OPEN ITEM: the data function
--                                               fn_GetCountriesStatesSocieties_JSON is kept as-is, but
--                                               the procedure name (Add_Pet) suggests pet-related
--                                               reference data (e.g. pet types / breeds). Please
--                                               confirm the function is the intended one.
--                                           14. OPEN ITEM: @unit_id is resolved for the authorisation
--                                               check only; it is not yet passed to the data function.
--                                           15. OPEN ITEM: @PassPhrase is still hard-coded (see TODO).
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Add_Pet_GET]
    @user_token VARCHAR(MAX),
    @ipadd      VARCHAR(250),
    @dinfo      VARCHAR(250)
AS
BEGIN
    --------------------------------------------------------------
    -- Session settings
    --  NOCOUNT   : suppress "rows affected" messages so they cannot
    --              interfere with the single result set returned.
    --  XACT_ABORT: any run-time error dooms the transaction and
    --              transfers control to the CATCH block.
    --------------------------------------------------------------
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    --------------------------------------------------------------
    -- 1. Variable declarations
    --------------------------------------------------------------
    -- Response envelope values
    DECLARE @HttpStatusCode INT              = 200;                                   -- Stays 200 until a check fails
    DECLARE @Message        VARCHAR(500)     = 'Request completed successfully.';     -- Human readable message
    DECLARE @ErrorCode      VARCHAR(50)      = NULL;                                  -- Machine-readable error code
    DECLARE @ErrorField     VARCHAR(50)      = NULL;                                  -- Input field responsible for the error
    DECLARE @DataJson       NVARCHAR(MAX)    = NULL;                                  -- "data" node of the response
    DECLARE @ErrorJson      NVARCHAR(MAX)    = NULL;                                  -- "error" node of the response
    DECLARE @MetaJson       NVARCHAR(MAX)    = NULL;                                  -- "meta" node of the response
    DECLARE @ResponseJson   NVARCHAR(MAX)    = NULL;                                  -- Final JSON returned to the caller
    DECLARE @RequestId      UNIQUEIDENTIFIER = NEWID();                               -- Correlation id for this call
    -- Transaction control
    DECLARE @OwnsTransaction BIT             = 0;                                     -- 1 when this procedure began the transaction
    -- Security / identity
    DECLARE @PassPhrase     VARCHAR(100)     = 'KTS';                                 -- TODO: move to a secure store (key vault / certificate)
    DECLARE @uid            BIGINT           = NULL;                                  -- User owning the validated session
    DECLARE @unit_id        BIGINT           = NULL;                                  -- Active unit of that user (match Niv_Residents.unit_id type)
    -- IP validation helpers
    DECLARE @IsValidIP      BIT              = 0;                                     -- 1 once the IP passes validation
    DECLARE @ColonCount     INT              = 0;                                     -- Number of ':' characters in @ipadd
    DECLARE @DblColonCount  INT              = 0;                                     -- Number of '::' occurrences (IPv6 compression)
    DECLARE @V6Left         VARCHAR(500);                                             -- IPv6 text before '::'
    DECLARE @V6Right        VARCHAR(500);                                             -- IPv6 text after '::'
    DECLARE @V6Pos          INT;                                                      -- Position of '::' in @ipadd
    -- Error details captured in CATCH (written to Niv_Proc_Error_Log)
    DECLARE @ErrNumber      INT;
    DECLARE @ErrMessage     NVARCHAR(4000);
    DECLARE @ErrLine        INT;
    --------------------------------------------------------------
    -- 2. Input sanitising
    --    NULL becomes '' and leading / trailing spaces are removed
    --    so the validation below only has to test for ''.
    --------------------------------------------------------------
    SET @user_token = LTRIM(RTRIM(ISNULL(@user_token, '')));
    SET @ipadd      = LTRIM(RTRIM(ISNULL(@ipadd, '')));
    SET @dinfo      = LTRIM(RTRIM(ISNULL(@dinfo, '')));
    BEGIN TRY
        ----------------------------------------------------------
        -- Start a transaction only if the caller has not already
        -- opened one. Nothing is modified by this procedure, but a
        -- transaction keeps all reads consistent and satisfies the
        -- team standard (TRY / CATCH + BEGIN / COMMIT TRAN).
        ----------------------------------------------------------
        IF @@TRANCOUNT = 0
        BEGIN
            BEGIN TRANSACTION;
            SET @OwnsTransaction = 1;
        END;
        ----------------------------------------------------------
        -- 3. Basic input validation (first failure wins)
        ----------------------------------------------------------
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
        END;
        ----------------------------------------------------------
        -- 4. IP address format validation (IPv4 / IPv6)
        --    Only runs while the request is still valid (200).
        ----------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SET @ColonCount = LEN(@ipadd) - LEN(REPLACE(@ipadd, ':', ''));
            IF @ipadd LIKE '%.%' AND @ColonCount = 0
            BEGIN
                -------------------------------------------------------
                -- Candidate IPv4: exactly 4 octets, digits and dots only,
                -- each octet 0-255 with no leading zeros. Empty octets
                -- ("..", or a leading / trailing dot) fail the LEN = 0 test.
                -------------------------------------------------------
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
                END;
            END
            ELSE IF @ColonCount >= 2 AND @ipadd NOT LIKE '%.%'
            BEGIN
                -------------------------------------------------------
                -- Candidate IPv6: hex digits and colons only, at most one
                -- "::" compression, each group 1-4 hex characters, exactly
                -- 8 groups when uncompressed, or at most 7 explicit groups
                -- when compressed ("::" stands for one or more zero groups).
                -- Note: IPv4-mapped (::ffff:1.2.3.4) and zone-id (%eth0)
                -- formats are intentionally not accepted.
                -------------------------------------------------------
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
                        END;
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
        ----------------------------------------------------------
        -- 5. Session validation (session token OR refresh token)
        --    Latest-expiring active, non-expired session wins.
        --    PERFORMANCE NOTE: decrypting every row prevents index use.
        --    Consider storing a SHA2_256 hash of the token and comparing
        --    hashes instead.
        --    The binary collation makes the token comparison
        --    case-sensitive and accent-sensitive (tokens are secrets).
        ----------------------------------------------------------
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
        ----------------------------------------------------------
        -- 6. Resolve the user's active unit (residency)
        --    A valid user without an active residency is authenticated
        --    but not permitted to use this feature -> 403 Forbidden.
        ----------------------------------------------------------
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
        ----------------------------------------------------------
        -- 7. Build the "data" node
        --    The function must return a valid JSON document. If it
        --    returns malformed JSON the response would be corrupt,
        --    so it is trapped here and reported as a 500.
        ----------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SET @DataJson = dbo.NIV_fn_Breed_By_Type(NULL);
            IF @DataJson IS NOT NULL AND ISJSON(@DataJson) = 0
            BEGIN
                SET @DataJson       = NULL;
                SET @HttpStatusCode = 500;
                SET @ErrorCode      = 'INTERNAL_ERROR';
                SET @ErrorField     = NULL;
                SET @Message        = 'An unexpected error occurred. Please try again later.';
            END
            ELSE
            BEGIN
                SET @Message = 'Data retrieved successfully.';
            END;
        END;
        ----------------------------------------------------------
        -- 8. Commit
        --    Nothing is modified by this procedure; the commit simply
        --    releases the transaction (only if this procedure owns it).
        ----------------------------------------------------------
        IF @OwnsTransaction = 1 AND @@TRANCOUNT > 0
        BEGIN
            COMMIT TRANSACTION;
        END;
    END TRY
    BEGIN CATCH
        ----------------------------------------------------------
        -- 9. Error handling
        ----------------------------------------------------------
        -- Capture error details before any other statement resets them.
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        -- Roll back the transaction this procedure started
        -- (XACT_STATE <> 0 covers doomed transactions).
        IF @OwnsTransaction = 1 AND XACT_STATE() <> 0
        BEGIN
            ROLLBACK TRANSACTION;
        END;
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
    --------------------------------------------------------------
    -- 10. Build the standard JSON response (single exit point)
    --     Shape: { success, status_code, message, data, error, meta }
    --     INCLUDE_NULL_VALUES keeps every key present so clients can
    --     rely on a fixed contract (data = null on failure, etc.).
    --------------------------------------------------------------
    -- "error" node: only populated when something failed
    IF @ErrorCode IS NOT NULL
    BEGIN
        SET @ErrorJson = (
            SELECT @ErrorCode  AS [code],
                   @ErrorField AS [field]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END;
    -- "meta" node: request correlation id + UTC timestamp (ISO-8601)
    SET @MetaJson = (
        SELECT CONVERT(VARCHAR(36), @RequestId)                          AS [request_id],
               CONVERT(VARCHAR(30), SYSUTCDATETIME(), 126) + 'Z'         AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    -- Final envelope. JSON_QUERY embeds each node as real JSON instead of
    -- an escaped string.
    SET @ResponseJson = (
        SELECT CAST(CASE WHEN @HttpStatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS [success],
               @HttpStatusCode                                                              AS [status_code],
               @Message                                                                     AS [message],
               JSON_QUERY(@DataJson)                                                        AS [data],
               JSON_QUERY(@ErrorJson)                                                       AS [error],
               JSON_QUERY(@MetaJson)                                                        AS [meta]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    --------------------------------------------------------------
    -- 11. Return the response (one row, one column)
    --------------------------------------------------------------
    SELECT @ResponseJson AS ResponseJson;
END
GO
