/****** Object:  StoredProcedure [dbo].[USP_Get_Vehicle_Brands_Json]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created By:   Venkata Ramana
-- Create date:  11-Oct-2026
-- Modified:     12-Oct-2026 - Refactor: HTTP codes, bug fixes, single session lookup,
--                             resident authorization, response-envelope standardization
-- Description:  Returns the vehicle-brand master data as a JSON document.
--               The caller must supply a valid session / refresh token, the
--               client IP address (IPv4 or IPv6) and device information.
--               All outcomes (success and failure) are returned as a single
--               JSON envelope in one column named [Result].
--
-- Parameters:
--               @user_token  VARCHAR(MAX)  - Session token or refresh token of an active session
--               @ipadd       VARCHAR(500)  - Client IP address (IPv4 or IPv6, max 45 characters)
--               @dinfo       VARCHAR(500)  - Client device information
--
-- Returns:      One row, one column [Result] (NVARCHAR(MAX)) holding JSON.
--
--   Success (HTTP 200) - envelope is produced by dbo.fn_Get_Vehicle_Brands_Json:
--   {
--     "success": true,
--     "statusCode": 200,
--     "message": "Master data retrieved successfully.",
--     "data": [ ... ],
--     "errors": null,
--     "meta": { "version": "1.0", "requestId": "...", "generatedAtUtc": "..." }
--   }
--
--   Failure - same structure, success = false, data = null, errors populated:
--   {
--     "success": false,
--     "statusCode": 400,
--     "message": "IP address is invalid.",
--     "data": null,
--     "errors": [ { "code": "IP_INVALID", "field": "ipadd", "message": "IP address is invalid." } ],
--     "meta": { "version": "1.0", "requestId": "...", "generatedAtUtc": "..." }
--   }
--
--   HTTP status codes used:
--     200 OK                     - Data returned
--     400 Bad Request            - Missing / malformed ipadd or dinfo
--     401 Unauthorized           - Missing / invalid token, or session expired
--     403 Forbidden              - Valid session, but user has no active residency
--     500 Internal Server Error  - Unexpected error or master data unavailable
--
-- Change log:
--   Date         Author            Description
--   -----------  ----------------  -----------------------------------------------------
--   12-Oct-2026  Venkata Ramana    Initial version.
--   12-Oct-2026  Venkata Ramana    - Removed NOLOCK on session validation (dirty reads
--                                    are unsafe for authentication).
--                                  - Token comparison made case-sensitive (binary collation).
--                                  - Added IP length guard (max 45 chars) before parsing.
--                                  - Added ISJSON check on the function output.
--                                  - Per-failure machine-readable error codes and field names.
--                                  - Timestamp now ISO-8601 UTC with 'Z' suffix; added requestId.
--                                  - CATCH block now captures error details for logging.
--                                  - Corrected spelling; standardized indentation and comments.
--   12-Oct-2026  Venkata Ramana    - BUG: session lookup ran twice (EXISTS + SELECT @uid) and the
--                                    second run was outside the status check. Replaced with ONE
--                                    TOP (1) lookup that both validates the session and returns
--                                    the user id (no redundant decryption of every session row).
--                                  - BUG: @uid assignment from multiple matching sessions was
--                                    non-deterministic. Now ORDER BY expires_on DESC.
--                                  - BUG: NOLOCK on Niv_Residents removed (authorization read).
--                                  - BUG: scalar subquery passed into the function could return
--                                    0 rows (NULL unit) or >1 rows (error 512). Replaced with a
--                                    deterministic TOP (1) lookup into @unit_id; no active
--                                    residency now returns 403 RESIDENT_NOT_FOUND.
--                                  - Added token length guard (4000) before decryption/compare.
--                                  - Single @RequestId generated once and reused in all envelopes.
--                                  - All variables declared in one block; header dates corrected.
--                                  - Code de-duplicated: each fact is derived exactly once
--                                    (session -> user -> unit -> data), one status/error holder.
-- =============================================
CREATE PROCEDURE [dbo].[USP_Get_Vehicle_Brands_Json]
    @user_token VARCHAR(MAX),
    @ipadd      VARCHAR(500),
    @dinfo      VARCHAR(500)
AS
BEGIN
    SET NOCOUNT ON;     -- Prevent extra result sets from interfering with the SELECT
    SET XACT_ABORT ON;  -- Roll back the whole transaction on a run-time error
    /* ------------------------------------------------------------------
       Input normalization
       NULL values become empty strings; leading/trailing spaces removed.
       ------------------------------------------------------------------ */
    SET @user_token = LTRIM(RTRIM(ISNULL(@user_token, '')));
    SET @ipadd      = LTRIM(RTRIM(ISNULL(@ipadd, '')));
    SET @dinfo      = LTRIM(RTRIM(ISNULL(@dinfo, '')));
    /* ------------------------------------------------------------------
       Local variables
       ------------------------------------------------------------------ */
    -- Response state
    DECLARE @HttpStatusCode INT              = 200;     -- 200 = OK until a check fails
    DECLARE @Message        VARCHAR(500)     = 'Master data retrieved successfully.';
    DECLARE @ErrorCode      VARCHAR(50)      = NULL;    -- Machine-readable error code
    DECLARE @ErrorField     VARCHAR(50)      = NULL;    -- Input field responsible for the error
    DECLARE @JsonOutput     NVARCHAR(MAX)    = NULL;    -- Final JSON returned to the caller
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
    -- Error details captured in CATCH (for the error-log table)
    DECLARE @ErrNumber      INT;
    DECLARE @ErrMessage     NVARCHAR(4000);
    DECLARE @ErrLine        INT;
    BEGIN TRY
        BEGIN TRANSACTION;
        /* --------------------------------------------------------------
           Step 1: Mandatory input checks
           Order matters: the first failing check decides the response.
           -------------------------------------------------------------- */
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
        /* --------------------------------------------------------------
           Step 2: IP address format validation (IPv4 / IPv6)
           Skipped when an earlier check has already failed.
           -------------------------------------------------------------- */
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
        /* --------------------------------------------------------------
           Step 3: Session validation (only if no earlier check failed)
           ONE lookup both validates the session and returns the user id.
           The token must match the session token or refresh token of an
           active, unexpired session.
           - No NOLOCK: authentication must never rely on dirty reads.
           - Binary collation: tokens are compared case-sensitively.
           - TOP (1) + ORDER BY: deterministic user if several rows match.
           - Assumes expires_on is stored in server local time (GETDATE()).
             Switch to GETUTCDATE() if the column holds UTC values.
           -------------------------------------------------------------- */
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
        /* --------------------------------------------------------------
           Step 4: Resolve the user's active unit (authorization)
           No NOLOCK: this read drives an access decision.
           A user without an active residency is authenticated but not
           permitted to see unit-scoped master data -> 403.
           -------------------------------------------------------------- */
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
        /* --------------------------------------------------------------
           Step 5: Fetch the master data
           The function returns the complete success envelope. NULL or
           invalid JSON is treated as a server-side failure.
           -------------------------------------------------------------- */
        IF @HttpStatusCode = 200
        BEGIN
            SET @JsonOutput = dbo.fn_Get_Vehicle_Brands_Json(@unit_id);
            IF @JsonOutput IS NULL OR ISJSON(@JsonOutput) = 0
            BEGIN
                SET @HttpStatusCode = 500;
                SET @ErrorCode      = 'DATA_UNAVAILABLE';
                SET @ErrorField     = NULL;
                SET @Message        = 'Unable to retrieve master data.';
                SET @JsonOutput     = NULL;
            END
        END
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        -- Roll back any open (or doomed) transaction
        IF XACT_STATE() <> 0
        BEGIN
            ROLLBACK TRANSACTION;
        END
        -- Capture error details; never expose them to the caller
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        -- TODO: insert @RequestId, @ErrNumber, @ErrMessage, @ErrLine, ERROR_PROCEDURE()
        --       into an error-log table (outside the rolled-back transaction).
        SET @HttpStatusCode = 500;
        SET @ErrorCode      = 'INTERNAL_ERROR';
        SET @ErrorField     = NULL;
        SET @Message        = 'An unexpected error occurred. Please try again later.';
        SET @JsonOutput     = NULL;
    END CATCH
    /* ------------------------------------------------------------------
       Step 6: Build and return the JSON response
       Success: return the envelope produced by the function as-is.
       Failure: build an error envelope with the same structure.
       ------------------------------------------------------------------ */
    IF @HttpStatusCode <> 200
    BEGIN
        SET @JsonOutput =
        (
            SELECT
                CAST(0 AS BIT)              AS success,
                @HttpStatusCode             AS statusCode,
                @Message                    AS message,
                CAST(NULL AS NVARCHAR(MAX)) AS data,
                JSON_QUERY((
                    SELECT
                        @ErrorCode  AS code,
                        @ErrorField AS field,
                        @Message    AS message
                    FOR JSON PATH, INCLUDE_NULL_VALUES
                ))                                                  AS errors,
                N'1.0'                                              AS [meta.version],
                CONVERT(VARCHAR(36), @RequestId)                    AS [meta.requestId],
                CONVERT(VARCHAR(23), SYSUTCDATETIME(), 126) + 'Z'   AS [meta.generatedAtUtc]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    SELECT @JsonOutput AS Result;
END
GO
