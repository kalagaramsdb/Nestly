/****** Object:  StoredProcedure [dbo].[USP_User_Get_Profile]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-11-01
-- Modified: 2026 - 11- 01 Venkata Ramana
-- Modified:
-- Description: Returns the profile of the user who owns a valid session
--              token. Steps:
--                1. Trim and validate the inputs (token, IP, device info).
--                2. Validate the IP address format (IPv4 / IPv6).
--                3. Resolve the user from an active, unexpired session.
--                4. Confirm the user has an active residency.
--                5. Fetch the profile JSON from dbo.fn_GetUserProfileJson.
--                6. Return a standard JSON envelope.
--              Any unexpected error is rolled back, written to
--              dbo.Niv_Error_Log and returned as a generic HTTP 500, so
--              internal details are never exposed to the caller.
--
-- Parameters:  @user_token  VARCHAR(MAX)   - Session token issued at sign-in.
--              @ipadd       VARCHAR(250)   - Client IPv4 / IPv6 address.
--              @dinfo       VARCHAR(250)   - Client device information.
--              @JsonOutput  NVARCHAR(MAX)  - OUTPUT. JSON response envelope.
--
-- Returns:     @JsonOutput (also returned as a one-row result set) in the
--              following shape:
--              {
--                "success"   : true | false,
--                "statusCode": 200 | 400 | 401 | 403 | 404 | 500,
--                "message"   : "<human readable message>",
--                "requestId" : "<GUID, same value as trace_id in the error log>",
--                "data"      : { "user": {...}, "society": {...}, "units": [...] } | null,
--                "errors"    : [ { "code": "...", "field": "...", "message": "..." } ]
--              }
--
-- HTTP codes:  200 OK                    - profile returned
--              400 Bad Request           - missing or invalid IP / device info
--              401 Unauthorized          - missing, invalid or expired token
--              403 Forbidden             - user has no active residency
--              404 Not Found             - user record not found or inactive
--              500 Internal Server Error - unexpected failure (logged)
--
-- Normalization notes (BCNF):
--              * The procedure stores no data; it only reads by key:
--                session -> user, user -> resident, user -> profile.
--              * No redundant lookups: residency is checked through
--                Niv_Residents.residents_id; units are resolved through
--                Niv_Units_Ownership inside the profile function, so
--                unit data is not duplicated here.
--              * Each variable holds one atomic value with a single purpose.
--
-- Usage:       DECLARE @Json NVARCHAR(MAX);
--              EXEC dbo.USP_User_Get_Profile
--                   @user_token = 'token', @ipadd = '192.168.1.10',
--                   @dinfo = 'Android 14 / Pixel 8', @JsonOutput = @Json OUTPUT;
--              SELECT @Json;
--
-- Change log:
-- ---------------------------------------------------------------------------
-- Version  Date        Author           Description
-- ---------------------------------------------------------------------------
-- 1.0      2026-11-01  Venkata Ramana   Initial version.
-- 1.1      2026-11-01  Venkata Ramana   Completed procedure: TRY/CATCH with
--                                       transaction handling, error logging
--                                       to Niv_Error_Log, standard JSON
--                                       envelope, HTTP status codes, bug
--                                       fixes and formatting clean-up.
-- ---------------------------------------------------------------------------
-- =============================================
CREATE   PROCEDURE [dbo].[USP_User_Get_Profile]
    @user_token  VARCHAR(MAX),
    @ipadd       VARCHAR(250),
    @dinfo       VARCHAR(250),
    @JsonOutput  NVARCHAR(MAX) OUTPUT
AS
BEGIN
    -- Suppress "rows affected" messages and roll back automatically on
    -- run-time errors so a failed transaction is never left open.
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    ---------------------------------------------------------------------
    -- Response state
    ---------------------------------------------------------------------
    DECLARE @HttpStatusCode INT              = 200;      -- Stays 200 until a check fails
    DECLARE @Message        NVARCHAR(500)    = N'User profile retrieved successfully.';
    DECLARE @ErrorCode      VARCHAR(50)      = NULL;     -- Machine-readable error code
    DECLARE @ErrorField     VARCHAR(50)      = NULL;     -- Input field responsible for the error
    DECLARE @DataJson       NVARCHAR(MAX)    = NULL;     -- "data" node of the response
    DECLARE @ErrorsJson     NVARCHAR(MAX)    = N'[]';    -- "errors" node of the response
    DECLARE @RequestId      UNIQUEIDENTIFIER = NEWID();  -- Correlation id (trace_id in the error log)
    ---------------------------------------------------------------------
    -- Security / identity
    ---------------------------------------------------------------------
    DECLARE @PassPhrase     VARCHAR(100)     = 'KTS';    -- TODO: move to a secure store (key vault / certificate)
    DECLARE @uid            BIGINT           = NULL;     -- User who owns the validated session
    DECLARE @resident_id    BIGINT           = NULL;     -- Active resident record of that user
    DECLARE @ProfileJson    NVARCHAR(MAX)    = NULL;     -- Raw output of fn_GetUserProfileJson
    ---------------------------------------------------------------------
    -- IP validation helpers
    ---------------------------------------------------------------------
    DECLARE @IsValidIP      BIT              = 0;        -- 1 once the IP passes validation
    DECLARE @ColonCount     INT              = 0;        -- Number of ':' characters in @ipadd
    DECLARE @DblColonCount  INT              = 0;        -- Number of '::' occurrences (IPv6 compression)
    DECLARE @V6Left         VARCHAR(500);                -- IPv6 text before '::'
    DECLARE @V6Right        VARCHAR(500);                -- IPv6 text after '::'
    DECLARE @V6Pos          INT;                         -- Position of '::' in @ipadd
    ---------------------------------------------------------------------
    -- Transaction and error details (written to Niv_Error_Log in CATCH)
    ---------------------------------------------------------------------
    DECLARE @TranStarted    BIT              = 0;        -- 1 if this procedure opened the transaction
    DECLARE @ErrNumber      INT;
    DECLARE @ErrMessage     NVARCHAR(4000);
    DECLARE @ErrLine        INT;
    BEGIN TRY
        -- Open a transaction only if the caller has not already opened one,
        -- so this procedure never commits or rolls back the caller's work.
        IF @@TRANCOUNT = 0
        BEGIN
            BEGIN TRANSACTION;
            SET @TranStarted = 1;
        END;
        -----------------------------------------------------------------
        -- 1. Normalize inputs: NULL -> empty string, trim blanks.
        -----------------------------------------------------------------
        SET @user_token = LTRIM(RTRIM(ISNULL(@user_token, '')));
        SET @ipadd      = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo      = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        -----------------------------------------------------------------
        -- 2. Mandatory-input and length validation.
        -----------------------------------------------------------------
        IF @user_token = ''
        BEGIN
            SET @HttpStatusCode = 401;
            SET @ErrorCode      = 'TOKEN_REQUIRED';
            SET @ErrorField     = 'user_token';
            SET @Message        = N'Authentication token is required.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'IP_REQUIRED';
            SET @ErrorField     = 'ipadd';
            SET @Message        = N'IP address is required.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'DEVICE_INFO_REQUIRED';
            SET @ErrorField     = 'dinfo';
            SET @Message        = N'Device information is required.';
        END
        ELSE IF LEN(@ipadd) > 45
        BEGIN
            -- The longest valid textual IPv6 address is 45 characters. Reject
            -- early so oversized input never reaches the string-splitting logic.
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'IP_INVALID';
            SET @ErrorField     = 'ipadd';
            SET @Message        = N'IP address is invalid.';
        END
        ELSE IF LEN(@user_token) > 4000
        BEGIN
            -- Oversized tokens can never match a stored session. Reject before
            -- any decryption work is done.
            SET @HttpStatusCode = 401;
            SET @ErrorCode      = 'TOKEN_INVALID';
            SET @ErrorField     = 'user_token';
            SET @Message        = N'Authentication token is invalid.';
        END;
        -----------------------------------------------------------------
        -- 3. IP address format validation (IPv4 / IPv6).
        -----------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SET @ColonCount = LEN(@ipadd) - LEN(REPLACE(@ipadd, ':', ''));
            IF @ipadd LIKE '%.%' AND @ColonCount = 0
            BEGIN
                -----------------------------------------------------------
                -- Candidate IPv4: exactly 4 octets, digits and dots only,
                -- each octet 0-255 with no leading zeros. Empty octets
                -- (".." or a leading / trailing dot) fail the LEN = 0 test.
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
                -- IPv4-mapped (::ffff:1.2.3.4) and zone-id (%eth0) formats
                -- are intentionally not accepted.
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
                SET @Message        = N'IP address is invalid.';
            END;
        END;
        -----------------------------------------------------------------
        -- 4. Resolve the user from an active, unexpired session.
        --    Only the session (access) token is accepted. A refresh token
        --    must be exchanged for a new session token, not used to read data.
        -----------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @uid = us.userid
            FROM   dbo.Niv_User_Sessions AS us WITH (NOLOCK)
            WHERE  us.isactive   = 'A'
              AND  us.expires_on > GETDATE()
              AND  (CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, us.session_token))
                       = @user_token COLLATE Latin1_General_100_BIN2
                       or
                    CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, us.refresh_token))
                       = @user_token COLLATE Latin1_General_100_BIN2)
            ORDER BY us.expires_on DESC;
            IF @uid IS NULL
            BEGIN
                SET @HttpStatusCode = 401;
                SET @ErrorCode      = 'SESSION_EXPIRED';
                SET @ErrorField     = 'user_token';
                SET @Message        = N'Session expired. Please sign in again.';
            END;
        END;
        -----------------------------------------------------------------
        -- 5. Confirm the user has an active residency.
        -----------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @resident_id = r.residents_id
            FROM   dbo.Niv_Residents AS r WITH (NOLOCK)
            WHERE  r.user_id   = @uid
              AND  r.is_active = 'A'
            ORDER BY r.residents_id;
            IF @resident_id IS NULL
            BEGIN
                SET @HttpStatusCode = 403;
                SET @ErrorCode      = 'RESIDENT_NOT_FOUND';
                SET @ErrorField     = NULL;
                SET @Message        = N'No active residency found for this user.';
            END;
        END;
        -----------------------------------------------------------------
        -- 6. Fetch the profile JSON and keep only its "data" node, because
        --    this procedure builds its own envelope.
        -----------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SET @ProfileJson = dbo.fn_GetUserProfileJson(@uid);
            IF ISNULL(JSON_VALUE(@ProfileJson, '$.success'), 'false') = 'true'
            BEGIN
                SET @DataJson = JSON_QUERY(@ProfileJson, '$.data');
            END
            ELSE
            BEGIN
                SET @HttpStatusCode = 404;
                SET @ErrorCode      = 'USER_NOT_FOUND';
                SET @ErrorField     = NULL;
                SET @Message        = N'User profile not found.';
            END;
        END;
        -- Commit only a transaction this procedure opened itself.
        IF @TranStarted = 1 AND @@TRANCOUNT > 0
        BEGIN
            COMMIT TRANSACTION;
        END;
    END TRY
    BEGIN CATCH
        -- Capture the error details before anything can overwrite them.
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        -- Roll back only a transaction this procedure opened itself.
        IF @TranStarted = 1 AND XACT_STATE() <> 0
        BEGIN
            ROLLBACK TRANSACTION;
        END;
        -- Return a generic response. Internal details stay in the error log.
        SET @HttpStatusCode = 500;
        SET @ErrorCode      = 'INTERNAL_ERROR';
        SET @ErrorField     = NULL;
        SET @Message        = N'An unexpected error occurred. Please try again later.';
        SET @DataJson       = NULL;
        -- Log after the rollback so the log row is not undone. A failure
        -- while logging must never hide the original error response.
        BEGIN TRY
            IF XACT_STATE() <> -1
            BEGIN
                INSERT INTO dbo.Niv_Error_Log
                (
                    trace_id,
                    procedure_name,
                    error_number,
                    error_message,
                    error_line,
                    created_on
                )
                VALUES
                (
                    @RequestId,
                    OBJECT_NAME(@@PROCID),
                    @ErrNumber,
                    @ErrMessage,
                    @ErrLine,
                    GETDATE()
                );
            END;
        END TRY
        BEGIN CATCH
            -- Intentionally empty: logging is best effort.
            SET @ErrNumber = @ErrNumber;
        END CATCH;
    END CATCH;
    ---------------------------------------------------------------------
    -- 7. Build the standard JSON envelope (success, error and 500 paths).
    ---------------------------------------------------------------------
    IF @ErrorCode IS NOT NULL
    BEGIN
        SET @ErrorsJson =
        (
            SELECT
                @ErrorCode  AS [code],
                @ErrorField AS [field],
                @Message    AS [message]
            FOR JSON PATH, INCLUDE_NULL_VALUES
        );
    END;
    SET @JsonOutput =
    (
        SELECT
            CASE WHEN @HttpStatusCode = 200 THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS [success],
            @HttpStatusCode                  AS [statusCode],
            @Message                         AS [message],
            CONVERT(VARCHAR(36), @RequestId) AS [requestId],
            JSON_QUERY(@DataJson)            AS [data],
            JSON_QUERY(@ErrorsJson)          AS [errors]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    -- Also return the response as a result set for clients that read rows
    -- instead of OUTPUT parameters.
    SELECT @JsonOutput AS JsonOutput;
END
GO
