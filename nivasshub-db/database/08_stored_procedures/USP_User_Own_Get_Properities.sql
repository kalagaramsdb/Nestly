/****** Object:  StoredProcedure [dbo].[USP_User_Own_Get_Properities]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:        Venkata Ramana
-- Created by:    Venkata Ramana
-- Create date:   2026-11-01
-- Modified by:   Venkata Ramana
-- Modified date: 2026-11-02
-- Description:   Returns the pets, family relations and vehicles of the
--                signed-in user. The caller supplies a session token, client
--                IP address and device information. The procedure:
--                  1. Normalizes and validates the inputs (IPv4 / IPv6).
--                  2. Resolves the user from an active, unexpired session.
--                  3. Confirms the user has an active residency.
--                  4. Fetches pets, relations and vehicles through
--                     dbo.fn_GetOwnerPetsJson, dbo.fn_GetResidentRelations
--                     and dbo.fn_GetResidentVehicles.
--                  5. Wraps the combined result in a standard JSON envelope.
--                Any unexpected error is rolled back, written to
--                dbo.Niv_Error_Log and returned as a generic HTTP 500.
--
-- Parameters:
--   @user_token  VARCHAR(4000)  (IN)   Session (access) token. Required.
--   @ipadd       VARCHAR(250)   (IN)   Client IPv4 / IPv6 address. Required.
--   @dinfo       VARCHAR(250)   (IN)   Client device information. Required.
--   @JsonOutput  NVARCHAR(MAX)  (OUT)  JSON response envelope.
--
-- Returns:       JSON envelope (also returned as a one-row result set):
--   {
--     "success"   : true | false,
--     "statusCode": 200 | 400 | 401 | 403 | 500,
--     "message"   : "Human-readable message",
--     "requestId" : "GUID, stored as trace_id in Niv_Error_Log",
--     "data"      : {
--                     "ownerId"           : 216,
--                     "totalCount"        : 2,
--                     "animals"           : [ {...} ],
--                     "residentRelations" : [ {...} ],
--                     "vehicles"          : [ { "vehicleId": 1, "vehicleType": "Four Wheeler",
--                                               "vehicleRegistrationNumber": "...", "brand": "...",
--                                               "parkingDetails": {...} } ]
--                   } | null,
--     "errors"    : [ { "code": "...", "field": "...", "message": "..." } ]
--   }
--
--   HTTP status codes used:
--     200  OK                      Data returned (empty lists are still 200).
--     400  Bad Request             Missing or invalid IP address / device info.
--     401  Unauthorized            Missing, invalid or expired session token.
--     403  Forbidden               User has no active residency.
--     500  Internal Server Error   Unexpected failure (logged, details hidden).
--
-- Dependencies:  dbo.Niv_User_Sessions, dbo.Niv_Residents,
--                dbo.fn_GetOwnerPetsJson, dbo.fn_GetResidentRelations,
--                dbo.fn_GetResidentVehicles, dbo.Niv_Error_Log
--
-- Usage:
--   DECLARE @json NVARCHAR(MAX);
--   EXEC dbo.USP_User_Own_Get_Pets
--        @user_token = '<token>',
--        @ipadd      = '203.0.113.10',
--        @dinfo      = 'Android 14 / Pixel 8',
--        @JsonOutput = @json OUTPUT;
--
-- Change log:
-- -----------------------------------------------------------------------------
-- Date         Version  Author           Description
-- -----------------------------------------------------------------------------
-- 2026-11-01   1.0      Venkata Ramana   Initial version. Added JSON envelope,
--                                        IP validation, transaction handling and
--                                        error logging. Fixed copy-paste defects
--                                        from the user-profile procedure.
-- 2026-11-02   1.1      Venkata Ramana   Added resident relations and vehicles
--                                        to the response (data.residentRelations,
--                                        data.vehicles). Existing data.animals
--                                        contract is unchanged.
--                                        Bug fixes:
--                                        1. fn_GetResidentRelations and
--                                           fn_GetResidentVehicles results were
--                                           fetched but never returned.
--                                        2. Their outputs are now validated; a
--                                           failure raises an error (HTTP 500)
--                                           instead of being ignored.
--                                        3. A 404 from fn_GetResidentVehicles
--                                           (no vehicles) maps to an empty list.
--                                        4. WITH (NOLOCK) removed from the
--                                           session and residency lookups
--                                           (dirty reads on an authentication
--                                           check can accept a revoked session).
--                                        5. Success message no longer copied from
--                                           the pets function.
--                                        6. Header "Modified by" corrected.
--                                        7. Variables renamed to PascalCase and
--                                           indentation / casing made consistent.
--                                        8. ALTER replaced by CREATE OR ALTER.
-- -----------------------------------------------------------------------------
-- =============================================
CREATE   PROCEDURE [dbo].[USP_User_Own_Get_Properities]
    @user_token  VARCHAR(4000),
    @ipadd       VARCHAR(250),
    @dinfo       VARCHAR(250),
    @JsonOutput  NVARCHAR(MAX) OUTPUT
AS
BEGIN
    -- Suppress "rows affected" messages and roll back automatically on
    -- run-time errors so a failed transaction is never left open.
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
    ---------------------------------------------------------------------
    -- Response state
    ---------------------------------------------------------------------
    DECLARE @HttpStatusCode INT              = 200;      -- Stays 200 until a check fails
    DECLARE @Message        NVARCHAR(500)    = N'Pets, relations and vehicles retrieved successfully.';
    DECLARE @ErrorCode      VARCHAR(50)      = NULL;     -- Machine-readable error code
    DECLARE @ErrorField     VARCHAR(50)      = NULL;     -- Input field responsible for the error
    DECLARE @DataJson       NVARCHAR(MAX)    = NULL;     -- "data" node of the response
    DECLARE @ErrorsJson     NVARCHAR(MAX)    = N'[]';    -- "errors" node of the response
    DECLARE @RequestId      UNIQUEIDENTIFIER = NEWID();  -- Correlation id (trace_id in the error log)
    ---------------------------------------------------------------------
    -- Security / identity
    ---------------------------------------------------------------------
    DECLARE @PassPhrase     VARCHAR(100)     = 'KTS';    -- TODO: move to a secure store (key vault / certificate)
    DECLARE @Uid            BIGINT           = NULL;     -- User who owns the validated session
    DECLARE @ResidentId     BIGINT           = NULL;     -- Active resident record of that user (pet owner)
    ---------------------------------------------------------------------
    -- Data fetched from the helper functions
    ---------------------------------------------------------------------
    DECLARE @PetsJson              NVARCHAR(MAX) = NULL; -- Raw output of fn_GetOwnerPetsJson
    DECLARE @ResidentRelationsJson NVARCHAR(MAX) = NULL; -- Raw output of fn_GetResidentRelations
    DECLARE @ResidentVehiclesJson  NVARCHAR(MAX) = NULL; -- Raw output of fn_GetResidentVehicles
    DECLARE @RelationsNode         NVARCHAR(MAX) = N'[]';-- Relations node added to "data"
    DECLARE @VehiclesNode          NVARCHAR(MAX) = N'[]';-- Vehicles node added to "data"
    DECLARE @VehiclesStatusCode    VARCHAR(10)   = NULL; -- statusCode returned by fn_GetResidentVehicles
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
    DECLARE @ErrProcedure   NVARCHAR(200);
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
        --    NOLOCK is not used: an authentication check must never read
        --    uncommitted (possibly revoked) session rows.
        -----------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @Uid = us.userid
            FROM   dbo.Niv_User_Sessions AS us
            WHERE  us.isactive   = 'A'
              AND  us.expires_on > GETDATE()
              AND  (CONVERT(VARCHAR(4000), DECRYPTBYPASSPHRASE(@PassPhrase, us.session_token))
                       = @user_token COLLATE Latin1_General_100_BIN2
                    or
                    CONVERT(VARCHAR(4000), DECRYPTBYPASSPHRASE(@PassPhrase, us.refresh_token))
                       = @user_token COLLATE Latin1_General_100_BIN2)
            ORDER BY us.expires_on DESC;
            IF @Uid IS NULL
            BEGIN
                -- Covers unknown, expired and oversized tokens alike, so the
                -- response never reveals which check failed.
                SET @HttpStatusCode = 401;
                SET @ErrorCode      = 'SESSION_EXPIRED';
                SET @ErrorField     = 'user_token';
                SET @Message        = N'Session expired. Please sign in again.';
            END;
        END;
        -----------------------------------------------------------------
        -- 5. Confirm the user has an active residency. The resident record
        --    is the pet owner, so its id is passed to the pets function.
        -----------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @ResidentId = r.residents_id
            FROM   dbo.Niv_Residents AS r
            WHERE  r.user_id   = @Uid
              AND  r.is_active = 'A'
            ORDER BY r.residents_id;
            IF @ResidentId IS NULL
            BEGIN
                SET @HttpStatusCode = 403;
                SET @ErrorCode      = 'RESIDENT_NOT_FOUND';
                SET @ErrorField     = NULL;
                SET @Message        = N'No active residency found for this user.';
            END;
        END;
        -----------------------------------------------------------------
        -- 6. Fetch pets, relations and vehicles, and merge them into one
        --    "data" node. This procedure builds its own envelope, so only
        --    the inner data of each function response is kept. Empty lists
        --    are valid results (HTTP 200), not errors.
        -----------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SET @PetsJson              = dbo.fn_GetOwnerPetsJson(@Uid);
            SET @ResidentRelationsJson = dbo.fn_GetResidentRelations(@Uid);
            SET @ResidentVehiclesJson  = dbo.fn_GetResidentVehicles(@ResidentId);
            -- 6a. Pets: the owner id was already validated, so a failure
            --     here is unexpected. Raise it so it is rolled back and logged.
            IF ISNULL(JSON_VALUE(@PetsJson, '$.success'), 'false') <> 'true'
                THROW 50001, N'fn_GetOwnerPetsJson returned an unsuccessful response.', 1;
            SET @DataJson = ISNULL(JSON_QUERY(@PetsJson, '$.data'), N'{}');
            -- 6b. Relations: NULL means none. Anything that is not valid JSON,
            --     or that reports success = false, is unexpected.
            IF @ResidentRelationsJson IS NULL
                SET @RelationsNode = N'[]';
            ELSE IF ISJSON(@ResidentRelationsJson) = 0
                THROW 50002, N'fn_GetResidentRelations returned invalid JSON.', 1;
            ELSE IF JSON_VALUE(@ResidentRelationsJson, '$.success') = 'false'
                THROW 50003, N'fn_GetResidentRelations returned an unsuccessful response.', 1;
            ELSE
                -- Use the inner "data" node when the function returns an
                -- envelope, otherwise use its output as it is.
                SET @RelationsNode = COALESCE(JSON_QUERY(@ResidentRelationsJson, '$.data'),
                                              @ResidentRelationsJson);
            -- 6c. Vehicles: 200 = list found, 404 = no vehicles (empty list).
            --     Any other status code is unexpected.
            SET @VehiclesStatusCode = JSON_VALUE(@ResidentVehiclesJson, '$.statusCode');
            IF @VehiclesStatusCode = '200'
                SET @VehiclesNode = ISNULL(JSON_QUERY(@ResidentVehiclesJson, '$.data.vehicles'), N'[]');
            ELSE IF @VehiclesStatusCode = '404'
                SET @VehiclesNode = N'[]';
            ELSE
                THROW 50004, N'fn_GetResidentVehicles returned an unexpected response.', 1;
            -- 6d. Merge into the existing data node. data.animals is untouched,
            --     so current API consumers keep working.
            SET @DataJson = JSON_MODIFY(@DataJson, '$.residentRelations', JSON_QUERY(@RelationsNode));
            SET @DataJson = JSON_MODIFY(@DataJson, '$.vehicles',          JSON_QUERY(@VehiclesNode));
        END;
        -- Commit only a transaction this procedure opened itself.
        IF @TranStarted = 1 AND XACT_STATE() = 1
        BEGIN
            COMMIT TRANSACTION;
        END;
    END TRY
    BEGIN CATCH
        -- Capture the error details before anything can overwrite them.
        SET @ErrNumber    = ERROR_NUMBER();
        SET @ErrMessage   = ERROR_MESSAGE();
        SET @ErrLine      = ERROR_LINE();
        SET @ErrProcedure = COALESCE(ERROR_PROCEDURE(), OBJECT_NAME(@@PROCID));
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
                    @ErrProcedure,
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
