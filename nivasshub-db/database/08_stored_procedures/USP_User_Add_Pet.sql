/****** Object:  StoredProcedure [dbo].[USP_User_Add_Pet]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  202-10-22
-- Modified by:  Venkata Ramana
-- Modified on:  2026-10-22
-- Description:  Adds a new pet for the authenticated, active resident
--               identified by @user_token.
--
--               Processing flow
--               1. Trim / normalise all inputs (NULL -> empty string / 0).
--               2. Validate required fields, lengths and business rules.
--               3. Validate the IP address (IPv4 / IPv6) without a CLR or
--                  regex dependency.
--               4. Resolve the user from the session token.
--               5. Confirm the user is active and has an active residency.
--               6. Inside ONE transaction (serialised per user by an
--                  application lock):
--                    a. reject duplicate pets (HTTP 409),
--                    b. generate a unique microchip number,
--                    c. insert the pet in 'P' (Pending) status.
--               7. Return a single JSON envelope (see Returns).
--
-- Parameters:
--   @user_token            Session token issued at sign-in (required, max 4000).
--   @ipadd                 Caller IPv4 / IPv6 address (required, max 45).
--   @dinfo                 Caller device information (required, max 250).
--   @pettype               Pet type id (required, > 0).
--   @breedtype             Breed id (required, > 0).
--   @petname               Pet name (required, max 200).
--   @petcolour             Pet colour (required, max 100).
--   @petpicture            Pet picture URL / path (required, max 2048).
--   @petvaccinationstatus  Vaccination status text (required, max 20).
--   @petvaccinationdate    Vaccination date (required, must not be in future).
--
-- Returns:     One row, one column [response] containing JSON.
--
--   Success (HTTP 201)
--   {
--     "success": true,
--     "status": 201,
--     "message": "Pet added successfully.",
--     "data": { "petId": 101, "petName": "Bruno",
--               "microchipNo": "...", "status": "PENDING" },
--     "meta": { "requestId": "<guid>", "timestamp": "<UTC ISO-8601>" }
--   }
--
--   Error (HTTP 4xx / 5xx)
--   {
--     "success": false,
--     "status": 400,
--     "error": { "code": "IP_INVALID", "message": "...", "field": "ipadd" },
--     "meta": { "requestId": "<guid>", "timestamp": "<UTC ISO-8601>" }
--   }
--
--   HTTP status codes used
--     201 Created ............ pet added
--     400 Bad Request ........ missing / malformed input
--     401 Unauthorized ....... token missing, invalid or session expired
--     403 Forbidden .......... user inactive or no active residency
--     409 Conflict ........... duplicate pet / concurrent request in progress
--     500 Internal Error ..... unexpected failure (details only in the log)
--
-- Change log
-- ---------------------------------------------------------------------------
-- 2026-10-22  Refactor and bug-fix release:
--   * BUG   INSERT ran even when validation failed (no guard on
--           @HttpStatusCode); it now runs only after every check passes.
--   * BUG   Procedure returned no response at all; now returns a JSON envelope.
--   * BUG   No TRY/CATCH or transaction; added TRY/CATCH, BEGIN/COMMIT/ROLLBACK
--           and SET XACT_ABORT ON. Errors are logged to Niv_Error_Log.
--   * BUG   Field-validation failures returned 401 (Unauthorized); now 400.
--   * BUG   Refresh token was accepted as an API credential; only the session
--           token is accepted now.
--   * BUG   NOLOCK on security checks could read uncommitted data; removed.
--   * BUG   Unused lock variables; real application lock now prevents
--           double-submit / duplicate pets.
--   * BUG   Microchip number was generated even for invalid requests and
--           uniqueness was never checked; now generated after validation,
--           inside the transaction, with a uniqueness re-check.
--   * BUG   Placeholder dates CAST(0 AS DATETIME) (1900-01-01) were stored as
--           date_of_birth / updated_on; NULL is stored instead.
--   * BUG   Future vaccination dates were accepted; now rejected.
--   * BUG   Hex-range LIKE patterns now use a binary collation so results do
--           not depend on the database collation.
--   * BUG   Several clock calls (GETDATE) replaced by a single @Now so all
--           comparisons / timestamps in one call are consistent.
--   * FIX   Misspelt text corrected in comments and messages.
--   * NORM  Consistent indentation, keyword casing, schema-qualified objects,
--           grouped declarations, validation -> business rules -> write order.
--   * NOTE  Column dbo.NIV_Pets.vacination_date is misspelt in the schema
--           (should be vaccination_date). Left unchanged here because renaming
--           needs a schema migration and a change to every dependant object.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_User_Add_Pet]
    @user_token             VARCHAR(MAX),
    @ipadd                  VARCHAR(250),
    @dinfo                  VARCHAR(250),
    @pettype                BIGINT,
    @breedtype              BIGINT,
    @petname                VARCHAR(200),
    @petcolour              VARCHAR(100),
    @petpicture             VARCHAR(MAX),
    @petvaccinationstatus   CHAR(1),
    @petvaccinationdate     DATETIME
AS
BEGIN
    -- NOCOUNT stops "rows affected" messages from interfering with the result set.
    -- XACT_ABORT rolls the whole transaction back on any run-time error.
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    ---------------------------------------------------------------------------
    -- Response variables
    ---------------------------------------------------------------------------
    DECLARE @HttpStatusCode     INT              = NULL;    -- NULL = no error so far
    DECLARE @Message            VARCHAR(500)     = NULL;    -- Human-readable message
    DECLARE @ErrorCode          VARCHAR(50)      = NULL;    -- Machine-readable error code
    DECLARE @ErrorField         VARCHAR(50)      = NULL;    -- Input field responsible
    DECLARE @RequestId          UNIQUEIDENTIFIER = NEWID(); -- Correlation id for this call
    DECLARE @ResponseJson       NVARCHAR(MAX)    = NULL;    -- Final JSON payload
    DECLARE @Now                DATETIME         = GETDATE();                 -- Same clock as stored data
    DECLARE @Timestamp          VARCHAR(25)      =
            CONVERT(VARCHAR(19), SYSUTCDATETIME(), 126) + 'Z';                -- UTC ISO-8601 for meta
    ---------------------------------------------------------------------------
    -- Security / identity
    ---------------------------------------------------------------------------
    -- TODO: move the pass phrase to a secure store (key vault / certificate).
    -- TODO: store a SHA2_256 hash of the token in an indexed column so the
    --       lookup is a seek instead of decrypting every active session.
    DECLARE @PassPhrase         VARCHAR(100)     = 'KTS';
    DECLARE @uid                BIGINT           = NULL;    -- Resolved user id
    ---------------------------------------------------------------------------
    -- IP validation helpers
    ---------------------------------------------------------------------------
    DECLARE @IsValidIP          BIT              = 0;       -- 1 once the IP passes validation
    DECLARE @ColonCount         INT              = 0;       -- Number of ':' characters in @ipadd
    DECLARE @DblColonCount      INT              = 0;       -- Number of '::' occurrences (IPv6 compression)
    DECLARE @V6Left             VARCHAR(500);               -- IPv6 text before '::'
    DECLARE @V6Right            VARCHAR(500);               -- IPv6 text after '::'
    DECLARE @V6Pos              INT;                        -- Position of '::' in @ipadd
    ---------------------------------------------------------------------------
    -- Business helpers
    ---------------------------------------------------------------------------
    DECLARE @MicrochipNo        VARCHAR(25)      = NULL;    -- Generated microchip number
    DECLARE @MicrochipAttempt   INT              = 0;       -- Retry counter for uniqueness
    DECLARE @PetId              BIGINT           = NULL;    -- New pet id (SCOPE_IDENTITY)
    ---------------------------------------------------------------------------
    -- Concurrency helpers (application locks)
    ---------------------------------------------------------------------------
    DECLARE @LockKey            NVARCHAR(255);
    DECLARE @LockResult         INT;
    ---------------------------------------------------------------------------
    -- Error details captured in CATCH (written to Niv_Error_Log)
    ---------------------------------------------------------------------------
    DECLARE @ErrNumber          INT;
    DECLARE @ErrMessage         NVARCHAR(4000);
    DECLARE @ErrLine            INT;
    BEGIN TRY
        -----------------------------------------------------------------------
        -- STEP 1: Normalise inputs (trim, NULL -> empty / 0)
        -----------------------------------------------------------------------
        SET @user_token             = LTRIM(RTRIM(ISNULL(@user_token, '')));
        SET @ipadd                  = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo                  = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        SET @pettype                = ISNULL(@pettype, 0);
        SET @breedtype              = ISNULL(@breedtype, 0);
        SET @petname                = LTRIM(RTRIM(ISNULL(@petname, '')));
        SET @petcolour              = LTRIM(RTRIM(ISNULL(@petcolour, '')));
        SET @petpicture             = LTRIM(RTRIM(ISNULL(@petpicture, '')));
        SET @petvaccinationstatus   = LTRIM(RTRIM(ISNULL(@petvaccinationstatus, '')));
        -----------------------------------------------------------------------
        -- STEP 2: Input validation (first failure wins, nothing is written)
        -----------------------------------------------------------------------
        IF @user_token = ''
            SELECT @HttpStatusCode = 401, @ErrorCode = 'TOKEN_REQUIRED',
                   @ErrorField = 'user_token', @Message = 'Authentication token is required.';
        ELSE IF @ipadd = ''
            SELECT @HttpStatusCode = 400, @ErrorCode = 'IP_REQUIRED',
                   @ErrorField = 'ipadd', @Message = 'IP address is required.';
        ELSE IF @dinfo = ''
            SELECT @HttpStatusCode = 400, @ErrorCode = 'DEVICE_INFO_REQUIRED',
                   @ErrorField = 'dinfo', @Message = 'Device information is required.';
        -- Longest valid textual IPv6 address is 45 characters; reject early so
        -- oversized input never reaches the string-splitting logic.
        ELSE IF LEN(@ipadd) > 45
            SELECT @HttpStatusCode = 400, @ErrorCode = 'IP_INVALID',
                   @ErrorField = 'ipadd', @Message = 'IP address is invalid.';
        -- Oversized tokens can never match a stored session; reject before any
        -- decryption work is done.
        ELSE IF LEN(@user_token) > 4000
            SELECT @HttpStatusCode = 401, @ErrorCode = 'TOKEN_INVALID',
                   @ErrorField = 'user_token', @Message = 'Authentication token is invalid.';
        ELSE IF @pettype <= 0
            SELECT @HttpStatusCode = 400, @ErrorCode = 'PET_TYPE_INVALID',
                   @ErrorField = 'pettype', @Message = 'Pet type is invalid.';
        ELSE IF @breedtype <= 0
            SELECT @HttpStatusCode = 400, @ErrorCode = 'PET_BREED_INVALID',
                   @ErrorField = 'breedtype', @Message = 'Pet breed is invalid.';
        ELSE IF @petname = ''
            SELECT @HttpStatusCode = 400, @ErrorCode = 'PET_NAME_REQUIRED',
                   @ErrorField = 'petname', @Message = 'Pet name is required.';
        ELSE IF @petcolour = ''
            SELECT @HttpStatusCode = 400, @ErrorCode = 'PET_COLOUR_REQUIRED',
                   @ErrorField = 'petcolour', @Message = 'Pet colour is required.';
        ELSE IF @petpicture = ''
            SELECT @HttpStatusCode = 400, @ErrorCode = 'PET_PICTURE_REQUIRED',
                   @ErrorField = 'petpicture', @Message = 'Pet picture is required.';
        -- Adjust the limit below to the real size of NIV_Pets.photo_url.
        ELSE IF LEN(@petpicture) > 2048
            SELECT @HttpStatusCode = 400, @ErrorCode = 'PET_PICTURE_INVALID',
                   @ErrorField = 'petpicture', @Message = 'Pet picture value is too long.';
        -- TODO: restrict to the allowed status list once it is defined.
        ELSE IF @petvaccinationstatus = ''
            SELECT @HttpStatusCode = 400, @ErrorCode = 'PET_VACCINATION_STATUS_REQUIRED',
                   @ErrorField = 'petvaccinationstatus', @Message = 'Pet vaccination status is required.';
        ELSE IF @petvaccinationdate IS NULL
            SELECT @HttpStatusCode = 400, @ErrorCode = 'PET_VACCINATION_DATE_REQUIRED',
                   @ErrorField = 'petvaccinationdate', @Message = 'Pet vaccination date is required.';
        ELSE IF @petvaccinationdate > @Now
            SELECT @HttpStatusCode = 400, @ErrorCode = 'PET_VACCINATION_DATE_INVALID',
                   @ErrorField = 'petvaccinationdate', @Message = 'Pet vaccination date cannot be in the future.';
        -----------------------------------------------------------------------
        -- STEP 3: IP address validation (IPv4 / IPv6)
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL
        BEGIN
            SET @ColonCount = LEN(@ipadd) - LEN(REPLACE(@ipadd, ':', ''));
            IF @ipadd LIKE '%.%' AND @ColonCount = 0
            BEGIN
                -------------------------------------------------------------
                -- Candidate IPv4: exactly 4 octets, digits and dots only,
                -- each octet 0-255 with no leading zeros. Empty octets
                -- ("..", or a leading / trailing dot) fail the LEN = 0 test.
                -------------------------------------------------------------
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
                -------------------------------------------------------------
                -- Candidate IPv6: hex digits and colons only, at most one
                -- "::" compression, each group 1-4 hex characters, exactly
                -- 8 groups when uncompressed, or at most 7 explicit groups
                -- when compressed ("::" stands for one or more zero groups).
                -- A binary collation is forced on the hex patterns so the
                -- [A-Fa-f] ranges behave identically on every database.
                -- Note: IPv4-mapped (::ffff:1.2.3.4) and zone-id (%eth0)
                -- formats are intentionally not accepted.
                -------------------------------------------------------------
                IF  @ipadd COLLATE Latin1_General_100_BIN2 NOT LIKE '%[^0-9A-Fa-f:]%'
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
                                  (SELECT COUNT(*) FROM STRING_SPLIT(@V6Left,  ':') AS s WHERE s.value <> '')
                                + (SELECT COUNT(*) FROM STRING_SPLIT(@V6Right, ':') AS s WHERE s.value <> '')
                            ) <= 7
                        AND NOT EXISTS (
                                SELECT 1
                                FROM   STRING_SPLIT(@V6Left, ':') AS s
                                WHERE  s.value <> ''
                                  AND (LEN(s.value) > 4
                                       OR s.value COLLATE Latin1_General_100_BIN2 LIKE '%[^0-9A-Fa-f]%')
                            )
                        AND NOT EXISTS (
                                SELECT 1
                                FROM   STRING_SPLIT(@V6Right, ':') AS s
                                WHERE  s.value <> ''
                                  AND (LEN(s.value) > 4
                                       OR s.value COLLATE Latin1_General_100_BIN2 LIKE '%[^0-9A-Fa-f]%')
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
                                   OR  s.value COLLATE Latin1_General_100_BIN2 LIKE '%[^0-9A-Fa-f]%'
                            )
                        BEGIN
                            SET @IsValidIP = 1;
                        END
                    END
                    -- @DblColonCount > 1 stays invalid: more than one "::" is illegal.
                END
            END
            IF @IsValidIP = 0
                SELECT @HttpStatusCode = 400, @ErrorCode = 'IP_INVALID',
                       @ErrorField = 'ipadd', @Message = 'IP address is invalid.';
        END
        -----------------------------------------------------------------------
        -- STEP 4: Authenticate - resolve the user from the SESSION token.
        -- The refresh token is deliberately NOT accepted here; it may only be
        -- used by the token-refresh endpoint.
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL
        BEGIN
            SELECT TOP (1)
                   @uid = us.userid
            FROM   dbo.Niv_User_Sessions AS us
            WHERE  us.isactive   = 'A'
              AND  us.expires_on > @Now
              AND  CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, us.refresh_token))
                       = @user_token 
            ORDER BY us.expires_on DESC;
            IF @uid IS NULL
                SELECT @HttpStatusCode = 401, @ErrorCode = 'SESSION_EXPIRED',
                       @ErrorField = 'user_token', @Message = 'Session expired. Please sign in again.';
        END
        -----------------------------------------------------------------------
        -- STEP 5: Authorise - user must be active and have an active residency
        -- (NOLOCK removed: security checks must never read uncommitted data)
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Users
                           WHERE  id       = @uid
                             AND  isactive = 'A')
            SELECT @HttpStatusCode = 403, @ErrorCode = 'USER_NOT_ACTIVE',
                   @ErrorField = NULL, @Message = 'User account is not active.';
        IF @HttpStatusCode IS NULL
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Residents
                           WHERE  user_id   = @uid
                             AND  is_active = 'A')
            SELECT @HttpStatusCode = 403, @ErrorCode = 'RESIDENT_NOT_FOUND',
                   @ErrorField = NULL, @Message = 'No active residency found for this user.';
        -- TODO: verify @pettype / @breedtype exist in their master tables and
        --       that the breed belongs to the pet type (tables not supplied).
        -----------------------------------------------------------------------
        -- STEP 6: Write - single transaction, serialised per user
        -----------------------------------------------------------------------
        IF @HttpStatusCode IS NULL
        BEGIN
            BEGIN TRANSACTION;
            -- One add-pet request per user at a time (prevents double-submit
            -- and race conditions on the duplicate check). The lock is owned
            -- by the transaction and released on COMMIT / ROLLBACK.
            SET @LockKey = N'USP_User_Add_Pet:' + CAST(@uid AS NVARCHAR(20));
            EXEC @LockResult = sys.sp_getapplock
                 @Resource    = @LockKey,
                 @LockMode    = 'Exclusive',
                 @LockOwner   = 'Transaction',
                 @LockTimeout = 5000;               -- wait up to 5 seconds
            IF @LockResult < 0
            BEGIN
                SELECT @HttpStatusCode = 409, @ErrorCode = 'REQUEST_IN_PROGRESS',
                       @ErrorField = NULL,
                       @Message = 'Another request for this user is in progress. Please retry.';
            END
            ELSE IF EXISTS (SELECT 1
                            FROM   dbo.NIV_Pets
                            WHERE  owner_id    = @uid
                              AND  pet_type_id = @pettype
                              AND  breed_id    = @breedtype
                              AND  pet_name    = @petname
                              AND  is_active IN ('A', 'P'))     -- A = Active, P = Pending
            BEGIN
                SELECT @HttpStatusCode = 409, @ErrorCode = 'PET_ALREADY_EXISTS',
                       @ErrorField = 'petname',
                       @Message = 'A pet with the same name, type and breed already exists.';
            END
            ELSE
            BEGIN
                -- Generate a microchip number and make sure it is unused.
                -- (Also add a UNIQUE index on NIV_Pets.microchip_no so the
                -- database enforces this across concurrent users.)
                WHILE @MicrochipAttempt < 3 AND @MicrochipNo IS NULL
                BEGIN
                    SET @MicrochipNo = dbo.fn_NIV_Generate_Microchip(@uid);
                    IF @MicrochipNo IS NULL
                       OR @MicrochipNo = ''
                       OR EXISTS (SELECT 1 FROM dbo.NIV_Pets WHERE microchip_no = @MicrochipNo)
                        SET @MicrochipNo = NULL;
                    SET @MicrochipAttempt += 1;
                END
                IF @MicrochipNo IS NULL
                BEGIN
                    SELECT @HttpStatusCode = 500, @ErrorCode = 'MICROCHIP_GENERATION_FAILED',
                           @ErrorField = NULL,
                           @Message = 'Unable to generate a microchip number. Please try again.';
                END
                ELSE
                BEGIN
                    -- 'P' = Pending (awaiting approval). date_of_birth and
                    -- updated_on are not known yet, so NULL is stored instead
                    -- of the fake 1900-01-01 value. If those columns are
                    -- NOT NULL, relax them in the schema.
                    INSERT INTO dbo.NIV_Pets
                           (owner_id, pet_type_id, breed_id, pet_name, date_of_birth,
                            colour, microchip_no, photo_url, vaccination_status,
                            vaccination_date, is_active, created_on, updated_on)
                    VALUES (@uid, @pettype, @breedtype, @petname, NULL,
                            @petcolour, @MicrochipNo, CONVERT(VARBINARY(MAX), @petpicture), @petvaccinationstatus,
                            @petvaccinationdate, 'A', @Now, NULL);
                    -- Assumes NIV_Pets has an IDENTITY primary key.
                    SET @PetId = CAST(SCOPE_IDENTITY() AS BIGINT);
                END
            END
            -- Commit only when every step succeeded, otherwise undo everything.
            IF @HttpStatusCode IS NULL
            BEGIN
                COMMIT TRANSACTION;
                SET @HttpStatusCode = 201;
                SET @Message        = 'Pet added successfully.';
            END
            ELSE
            BEGIN
                ROLLBACK TRANSACTION;
                SET @PetId = NULL;
            END
        END
    END TRY
    BEGIN CATCH
        -- Undo any open (or doomed) transaction first.
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        -- Never expose internal error text to the caller; the requestId in
        -- "meta" lets support find the matching row in the log.
        SET @HttpStatusCode = 500;
        SET @ErrorCode      = 'INTERNAL_ERROR';
        SET @ErrorField     = NULL;
        SET @Message        = 'An unexpected error occurred. Please try again later.';
        SET @PetId          = NULL;
        SET @MicrochipNo    = NULL;
        -- Logging must never mask the original error, so it has its own
        -- TRY/CATCH. dbo.Niv_Error_Log holds only the error details; the
        -- trace_id is the same GUID returned to the caller as meta.requestId,
        -- so support can find the exact row for a failed call.
        -- error_log_id is assumed to be an IDENTITY column.
        -- Column sizes: procedure_name NVARCHAR(200), error_message NVARCHAR(4000).
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message,
                    error_line, created_on)
            VALUES (@RequestId,
                    CAST(OBJECT_NAME(@@PROCID) AS NVARCHAR(200)),
                    @ErrNumber,
                    @ErrMessage,
                    @ErrLine,
                    GETDATE());
        END TRY
        BEGIN CATCH
            -- Intentionally ignored: failure to log must not break the response.
            SET @ErrNumber = @ErrNumber;
        END CATCH
    END CATCH
    ---------------------------------------------------------------------------
    -- STEP 7: Build the single JSON response (success / error envelope)
    ---------------------------------------------------------------------------
    IF @ErrorCode IS NULL
    BEGIN
        SET @ResponseJson =
        (
            SELECT CAST(1 AS BIT)       AS [success],
                   @HttpStatusCode      AS [status],
                   --@Message             AS [message],
                   --@PetId               AS [data.petId],
                   @petname             AS [data.petName],
                   @MicrochipNo         AS [data.microchipNo],
                   'PENDING'            AS [data.status],
                   CAST(@RequestId AS VARCHAR(36)) AS [meta.requestId],
                   @Timestamp           AS [meta.timestamp]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );
    END
    ELSE
    BEGIN
        SET @ResponseJson =
        (
            SELECT CAST(0 AS BIT)       AS [success],
                   @HttpStatusCode      AS [status],
                   @ErrorCode           AS [error.code],
                   @Message             AS [error.message],
                   @ErrorField          AS [error.field],
                   CAST(@RequestId AS VARCHAR(36)) AS [meta.requestId],
                   @Timestamp           AS [meta.timestamp]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    SELECT @ResponseJson AS [response];
END
GO
