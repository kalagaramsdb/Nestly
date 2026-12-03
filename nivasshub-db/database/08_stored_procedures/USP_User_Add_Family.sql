/****** Object:  StoredProcedure [dbo].[USP_User_Add_Family]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  2026-10-21
-- Modified:     2026-10-21 - Venkata Ramana / bug-fix pass (see Change log)
-- Modified:     2026-11-04 - Venkata Ramana / error logging into Niv_Error_Log (see Change log 16-18)
-- Description:  Adds a family member (resident type 9, user type RES_FM) under the
--               calling resident's unit. The caller is identified by a session /
--               refresh token. Creates one row in Niv_Users (the family member's
--               login identity) and one row in Niv_Residents (the residency link),
--               atomically inside a single transaction.
--
--               Processing flow:
--                 1. Declare variables              7. Resolve caller's active residency
--                 2. Sanitise inputs                8. Business rule: same country
--                 3. Validate inputs                9. Lock -> duplicate checks -> INSERTs -> COMMIT
--                 4. Validate IPv4 / IPv6          10. CATCH: rollback + write Niv_Error_Log
--                 5. Validate session token        11. Build JSON response (single exit point)
--                 6. Load caller's society/country
--
-- Parameters:
--   @user_token     Session or refresh token of the calling resident (required)
--   @ipadd          Caller IP address, IPv4 or IPv6 (required, validated)
--   @dinfo          Caller device information (required, reserved for auditing)
--   @res_cont_code  Family member's mobile country code, "91" or "+91" (required)
--   @res_mob        Family member's mobile number, digits only, 6-15 digits (required)
--   @res_email      Family member's email (optional)
--   @res_name       Family member's name (required)
--   @res_relation   Relationship to the caller, e.g. SPOUSE, SON (required)
--
-- Returns:      One row, two columns:
--                 http_status_code  INT            - status the API layer should send
--                 response_json     NVARCHAR(MAX)  - JSON envelope:
--   {
--     "success": true | false,
--     "status":  201,
--     "message": "Family member added successfully.",
--     "data":    { "name": "", "relationship": "", "mobile_country_code": "",
--                  "ResTempPAssword": "", "mobile_masked": "" } | null,
--     "error":   { "code": "", "field": "", "detail": "" } | null,
--     "meta":    { "request_id": "<guid>", "timestamp": "<ISO-8601>" }
--   }
--   meta.request_id is the same GUID stored in Niv_Error_Log.trace_id, so support
--   can find the exact log row for any failed call.
--
-- HTTP status codes used:
--   201 Created                 - family member added
--   400 Bad Request            - missing / malformed input
--   401 Unauthorized           - token missing, invalid or session expired
--   403 Forbidden              - caller has no active residency / account
--   409 Conflict               - mobile or email already registered, or a
--                                concurrent request for the same person is running
--   422 Unprocessable Entity   - business rule failed (different country)
--   500 Internal Server Error  - unexpected failure (details only in Niv_Error_Log)
--
-- Tables used:
--   Niv_User_Sessions (read), Niv_Users (read/insert), Niv_Residents (read/insert),
--   Niv_Error_Log (insert, only from the CATCH block)
--
-- Change log:
--   2026-10-21  Venkata Ramana:
--     1. BUG: INSERTs ran even when validation had failed. All writes now execute
--        only when @HttpStatusCode is still 200, inside BEGIN TRAN / COMMIT.
--     2. BUG: default message said "Family relations retrieved successfully."
--        (copy/paste from a SELECT proc). Corrected for an add operation.
--     3. BUG: country check looked for ANY active user with that country code.
--        It now compares against the calling user's own country code.
--     4. BUG: unit / tower / floor were read by a second query without ORDER BY,
--        so they could belong to a different residency than @resid. Now read
--        together with @resid in ONE query.
--     5. BUG: no result was ever returned. Now returns a JSON envelope.
--     6. BUG: CATCH block / error log mentioned in comments but never
--        implemented. Added TRY/CATCH with rollback and error logging.
--     7. BUG: race condition - two parallel calls could register the same mobile /
--        email (encrypted values cannot carry a UNIQUE index). Serialised with
--        sp_getapplock inside the transaction.
--     8. Removed NOLOCK on duplicate checks (dirty reads could miss a row that
--        was just committed or see one that later rolls back).
--     9. Passphrase was hard-coded in 6 places; now a single variable.
--    10. soc_id sub-select was duplicated; fetched once into @soc_id.
--    11. Magic number 9 (resident type) replaced by named constant.
--    12. Added mobile, country code and email format validation.
--    13. Spelling fixed: RESIDEBT_* -> RESIDENT_*, "Mail" -> "Email",
--        "Cahnge" -> "Change", "indetation" -> "indentation".
--    14. HTTP codes aligned with REST conventions (201, 409, 422, 500).
--    15. Code normalised: one lookup per fact (no repeated sub-selects).
--   2026-11-04  Venkata Ramana:
--    16. CATCH block now inserts into dbo.Niv_Error_Log (trace_id = @RequestId,
--        procedure_name, error_number, error_message, error_line, created_on).
--        error_log_id is auto-increment and is not supplied.
--    17. Logging has its own nested TRY/CATCH so a logging failure never hides
--        the original error or breaks the JSON response.
--    18. procedure_name is stored as schema.name (dbo.USP_User_Add_Family) and
--        the log insert runs AFTER the rollback, so the log row is never rolled
--        back together with the failed work.
--
-- Known items for review (not changed here, need business / schema decisions):
--    a. Niv_Users.user_id is filled with UPPER(@res_name). Names are not unique,
--       so this can collide. Consider a generated unique login id.
--    b. email_verified / mobile_verified are set to 'Y' without verification.
--    c. Password_hash stores ENCRYPTBYPASSPHRASE(temp password). That is reversible
--       encryption, not a hash. Use a proper salted hash (PBKDF2/bcrypt/Argon2)
--       in the application layer.
--    d. The passphrase 'KTS' must move to a key vault / certificate / Always
--       Encrypted. Anyone with this source can decrypt all mobiles and emails.
--    e. The temporary password is derived from mobile + country code + time
--       (guessable) and is returned in plain text in the response JSON
--       (data.ResTempPAssword). Prefer a random one-time password / set-password
--       link, and make sure the API layer never logs this response.
--    f. user_id / resident_id are commented out of the response "data" object.
--       Re-enable them if the client needs the new record ids.
--    g. Schema normalisation (BCNF) - see the section just above the INSERTs.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_User_Add_Family]
    @user_token     VARCHAR(MAX),
    @ipadd          VARCHAR(250),
    @dinfo          VARCHAR(250),
    @res_cont_code  VARCHAR(20),
    @res_mob        VARCHAR(50),
    @res_email      VARCHAR(500),
    @res_name       VARCHAR(500),
    @res_relation   VARCHAR(500)
AS
BEGIN
    -- NOCOUNT: stops "rows affected" messages from interfering with the result set.
    -- XACT_ABORT: any run-time error dooms the transaction so CATCH always rolls back.
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    ---------------------------------------------------------------------------
    -- 1. Variable declarations
    ---------------------------------------------------------------------------
    -- Response state. Stays 200 until a check fails; set to 201 after the commit.
    DECLARE @HttpStatusCode     INT              = 200;
    DECLARE @Message            VARCHAR(500)     = 'Family member added successfully.';
    DECLARE @ErrorCode          VARCHAR(50)      = NULL;    -- Machine-readable error code
    DECLARE @ErrorField         VARCHAR(50)      = NULL;    -- Input field responsible
    DECLARE @RequestId          UNIQUEIDENTIFIER = NEWID(); -- Correlation id (= Niv_Error_Log.trace_id)
    DECLARE @ResponseJson       NVARCHAR(MAX);
    -- Security / identity
    DECLARE @PassPhrase         VARCHAR(100)     = 'KTS';   -- TODO: move to a secure store
    DECLARE @uid                BIGINT           = NULL;    -- User id owning the validated session
    DECLARE @soc_id             BIGINT           = NULL;    -- Society of the calling user (match Niv_Users.soc_id type)
    DECLARE @user_country_code  VARCHAR(20)      = NULL;    -- Calling user's mobile country code
    -- Calling user's active residency (all read in ONE query, see section 7)
    DECLARE @resid              BIGINT           = NULL;    -- Niv_Residents.residents_id
    DECLARE @resunitid          BIGINT           = NULL;
    DECLARE @restowerid         BIGINT           = NULL;
    DECLARE @resfloorid         BIGINT           = NULL;
    -- Newly created records
    DECLARE @NewUserId          BIGINT           = NULL;    -- Niv_Users.id of the family member
    DECLARE @NewResidentId      BIGINT           = NULL;    -- Niv_Residents.residents_id of the new row
    DECLARE @temppassword       VARCHAR(100)     = '';      -- Temporary password for the new user
    -- Constants
    DECLARE @ResidentTypeFamily INT              = 9;       -- Niv_Residents.resident_type for a family member
    DECLARE @UserTypeFamily     VARCHAR(10)      = 'RES_FM';-- Niv_Users.user_type for a family member
    -- IP validation helpers
    DECLARE @IsValidIP          BIT              = 0;       -- 1 once the IP passes validation
    DECLARE @ColonCount         INT              = 0;       -- Number of ':' characters in @ipadd
    DECLARE @DblColonCount      INT              = 0;       -- Number of '::' occurrences (IPv6 compression)
    DECLARE @V6Left             VARCHAR(500);               -- IPv6 text before '::'
    DECLARE @V6Right            VARCHAR(500);               -- IPv6 text after '::'
    DECLARE @V6Pos              INT;                        -- Position of '::' in @ipadd
    -- Concurrency helpers (application locks)
    DECLARE @LockKey            NVARCHAR(255);
    DECLARE @LockResult         INT;
    -- Error details captured in CATCH (written to Niv_Error_Log)
    DECLARE @ErrNumber          INT;
    DECLARE @ErrMessage         NVARCHAR(4000);
    DECLARE @ErrLine            INT;
    DECLARE @ErrProcName        NVARCHAR(400);
    BEGIN TRY
        -----------------------------------------------------------------------
        -- 2. Sanitise inputs
        --    NULL -> '' and trim, so every later check is a simple comparison.
        -----------------------------------------------------------------------
        SET @user_token    = LTRIM(RTRIM(ISNULL(@user_token, '')));
        SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        SET @res_cont_code = LTRIM(RTRIM(ISNULL(@res_cont_code, '')));
        SET @res_mob       = LTRIM(RTRIM(ISNULL(@res_mob, '')));
        SET @res_email     = LTRIM(RTRIM(ISNULL(@res_email, '')));
        SET @res_name      = LTRIM(RTRIM(ISNULL(@res_name, '')));
        SET @res_relation  = LTRIM(RTRIM(ISNULL(@res_relation, '')));
        -----------------------------------------------------------------------
        -- 3. Input validation (first failing rule wins)
        -----------------------------------------------------------------------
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
        ELSE IF @res_cont_code = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'RESIDENT_MOBILE_COUNTRY_CODE_REQUIRED';
            SET @ErrorField     = 'res_cont_code';
            SET @Message        = 'Resident mobile country code is required.';
        END
        ELSE IF @res_cont_code LIKE '%[^0-9+]%'
             OR LEN(REPLACE(@res_cont_code, '+', '')) NOT BETWEEN 1 AND 4
        BEGIN
            -- Accepts "91" or "+91": optional '+' followed by 1-4 digits (ITU country codes).
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'RESIDENT_MOBILE_COUNTRY_CODE_INVALID';
            SET @ErrorField     = 'res_cont_code';
            SET @Message        = 'Resident mobile country code is invalid.';
        END
        ELSE IF @res_mob = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'RESIDENT_MOBILE_NUMBER_REQUIRED';
            SET @ErrorField     = 'res_mob';
            SET @Message        = 'Resident mobile number is required.';
        END
        ELSE IF @res_mob LIKE '%[^0-9]%' OR LEN(@res_mob) NOT BETWEEN 6 AND 15
        BEGIN
            -- Digits only; E.164 allows at most 15 digits including the country code.
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'RESIDENT_MOBILE_NUMBER_INVALID';
            SET @ErrorField     = 'res_mob';
            SET @Message        = 'Resident mobile number is invalid.';
        END
        ELSE IF @res_email <> ''
             AND (@res_email NOT LIKE '_%@_%._%' OR @res_email LIKE '% %')
        BEGIN
            -- Lightweight format check only; real ownership proof is email verification.
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'RESIDENT_EMAIL_INVALID';
            SET @ErrorField     = 'res_email';
            SET @Message        = 'Resident email is invalid.';
        END
        ELSE IF @res_name = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'RESIDENT_NAME_REQUIRED';
            SET @ErrorField     = 'res_name';
            SET @Message        = 'Resident name is required.';
        END
        ELSE IF @res_relation = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'RESIDENT_RELATION_REQUIRED';
            SET @ErrorField     = 'res_relation';
            SET @Message        = 'Resident relation is required.';
        END;
        -----------------------------------------------------------------------
        -- 4. IP address validation (IPv4 / IPv6)
        -----------------------------------------------------------------------
        IF @HttpStatusCode = 200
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
                -- Note: IPv4-mapped (::ffff:1.2.3.4) and zone-id (%eth0)
                -- formats are intentionally not accepted.
                -------------------------------------------------------------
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
        -----------------------------------------------------------------------
        -- 5. Validate the session token (matches session OR refresh token)
        --    Tokens are stored encrypted, so each active session must be
        --    decrypted for the comparison. Performance tip: store a SHA-256
        --    hash of the token in an indexed column and look up by that.
        -----------------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @uid = us.userid
            FROM   dbo.Niv_User_Sessions AS us
            WHERE  us.isactive   = 'A'
              AND  us.expires_on > GETDATE()
              AND (
                       CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, us.session_token))
                           = @user_token COLLATE Latin1_General_100_BIN2
                    OR CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, us.refresh_token))
                           = @user_token COLLATE Latin1_General_100_BIN2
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
        -----------------------------------------------------------------------
        -- 6. Load the calling user's society and country (ONE lookup)
        --    Used for: the family member's soc_id, and the same-country rule.
        -----------------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SELECT @soc_id            = u.soc_id,
                   @user_country_code = u.mobile_Country_Code
            FROM   dbo.Niv_Users AS u
            WHERE  u.id       = @uid
              AND  u.isactive = 'A';
            IF @soc_id IS NULL
            BEGIN
                SET @HttpStatusCode = 403;
                SET @ErrorCode      = 'USER_NOT_ACTIVE';
                SET @ErrorField     = NULL;
                SET @Message        = 'User account is not active.';
            END
        END
        -----------------------------------------------------------------------
        -- 7. Resolve the user's active residency (unit, tower, floor)
        --    BUG FIX: id, unit, tower and floor now come from the SAME row.
        --    Previously a second query without ORDER BY could pick another row.
        -----------------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @resid      = r.residents_id,
                   @resunitid  = r.unit_id,
                   @restowerid = r.towerid,
                   @resfloorid = r.floorid
            FROM   dbo.Niv_Residents AS r
            WHERE  r.user_id   = @uid
              AND  r.is_active = 'A'
            ORDER BY r.unit_id;
            IF @resid IS NULL
            BEGIN
                SET @HttpStatusCode = 403;
                SET @ErrorCode      = 'RESIDENT_NOT_FOUND';
                SET @ErrorField     = NULL;
                SET @Message        = 'No active residency found for this user.';
            END
        END
        -----------------------------------------------------------------------
        -- 8. Business rule: family member must be in the same country as the user
        --    BUG FIX: previously checked "any active user has this country code".
        -----------------------------------------------------------------------
        IF @HttpStatusCode = 200 AND ISNULL(@user_country_code, '') <> @res_cont_code
        BEGIN
            SET @HttpStatusCode = 422;
            SET @ErrorCode      = 'FAMILY_MEMBER_COUNTRY_MISMATCH';
            SET @ErrorField     = 'res_cont_code';
            SET @Message        = 'User and family member should be from the same country.';
        END
        -----------------------------------------------------------------------
        -- 9. Write phase: lock -> duplicate checks -> inserts -> commit
        --    Everything below runs inside ONE transaction. Duplicate checks run
        --    AFTER taking the application locks, so two parallel requests for
        --    the same mobile / email cannot both pass the check.
        --    (Encrypted columns cannot have a UNIQUE index because
        --    ENCRYPTBYPASSPHRASE is salted and non-deterministic.)
        -----------------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            BEGIN TRANSACTION;
            -- 9a. Serialise requests for the same mobile number
            SET @LockKey = N'USP_User_Add_Family:MOB:' + @res_cont_code + N':' + @res_mob;
            EXEC @LockResult = sys.sp_getapplock
                 @Resource    = @LockKey,
                 @LockMode    = 'Exclusive',
                 @LockOwner   = 'Transaction',   -- released automatically on COMMIT / ROLLBACK
                 @LockTimeout = 5000;            -- milliseconds
            IF @LockResult < 0
            BEGIN
                SET @HttpStatusCode = 409;
                SET @ErrorCode      = 'REQUEST_IN_PROGRESS';
                SET @ErrorField     = NULL;
                SET @Message        = 'A request for this mobile number is already being processed. Please retry.';
            END
            -- 9b. Serialise requests for the same email (hashed: lock names are limited to 255 chars)
            IF @HttpStatusCode = 200 AND @res_email <> ''
            BEGIN
                SET @LockKey = N'USP_User_Add_Family:EML:'
                             + CONVERT(NVARCHAR(64), HASHBYTES('SHA2_256', LOWER(@res_email)), 2);
                EXEC @LockResult = sys.sp_getapplock
                     @Resource    = @LockKey,
                     @LockMode    = 'Exclusive',
                     @LockOwner   = 'Transaction',
                     @LockTimeout = 5000;
                IF @LockResult < 0
                BEGIN
                    SET @HttpStatusCode = 409;
                    SET @ErrorCode      = 'REQUEST_IN_PROGRESS';
                    SET @ErrorField     = NULL;
                    SET @Message        = 'A request for this email is already being processed. Please retry.';
                END
            END
            -- 9c. Duplicate mobile check (country code + number).
            --     NOLOCK removed: dirty reads could miss / invent duplicates.
            IF @HttpStatusCode = 200
               AND EXISTS (
                       SELECT 1
                       FROM   dbo.Niv_Users AS u
                       WHERE  u.mobile_Country_Code = @res_cont_code
                         AND  CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, u.mobile_number)) = @res_mob
                   )
            BEGIN
                SET @HttpStatusCode = 409;
                SET @ErrorCode      = 'MOBILE_ALREADY_REGISTERED';
                SET @ErrorField     = 'res_mob';
                SET @Message        = 'Mobile number is already registered.';
            END
            -- 9d. Duplicate email check (only when an email was supplied)
            IF @HttpStatusCode = 200
               AND @res_email <> ''
               AND EXISTS (
                       SELECT 1
                       FROM   dbo.Niv_Users AS u
                       WHERE  CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, u.email)) = @res_email
                   )
            BEGIN
                SET @HttpStatusCode = 409;
                SET @ErrorCode      = 'EMAIL_ALREADY_REGISTERED';
                SET @ErrorField     = 'res_email';
                SET @Message        = 'Email is already registered.';
            END
            IF @HttpStatusCode = 200
            BEGIN
                -------------------------------------------------------------------
                -- Schema note (BCNF): the INSERTs below must keep some redundant
                -- columns because the current schema requires them. Dependencies
                -- that violate BCNF and should be normalised in a schema change:
                --   * Niv_Residents.mobile_number, email  -> duplicate of
                --     Niv_Users (user_id -> mobile_number, email). Remove and JOIN.
                --   * Niv_Residents.towerid, floorid      -> determined by unit_id
                --     (unit_id -> towerid, floorid). Keep only unit_id and JOIN
                --     to the Unit table.
                --   * Niv_Residents.soc_id                -> determined by user_id /
                --     unit_id. Keep it in ONE place.
                --   * Niv_Users.user_id = UPPER(name)     -> derived value stored
                --     as a key; use a generated unique login id instead.
                --   * relationship                        -> free text; use a
                --     lookup table (relation_id -> relation_name).
                -------------------------------------------------------------------
                -- Country code without the '+' sign: "+91" and "91" both give "91"
                SET @temppassword = @res_mob + '_' + REPLACE(@res_cont_code, '+', '') + '_' + FORMAT(SYSDATETIME(), 'yyyyffffff');
                -- 9e. Create the family member's user identity
                INSERT INTO dbo.Niv_Users
                       (user_id, name, profile_pic_url, user_type, isactive,
                        email_verified, mobile_verified, created_on, updated_on, last_login_at,
                        email, mobile_number, Password_hash, soc_id, mobile_Country_Code)
                VALUES (UPPER(@res_name),
                        @res_name,
                        'N.A.',
                        @UserTypeFamily,
                        'A',
                        'Y',                                         -- REVIEW: set without verification
                        'Y',                                         -- REVIEW: set without verification
                        GETDATE(),
                        CAST(0 AS DATETIME),                         -- 1900-01-01 = "never updated"
                        CAST(0 AS DATETIME),                         -- 1900-01-01 = "never logged in"
                        ENCRYPTBYPASSPHRASE(@PassPhrase, @res_email),
                        ENCRYPTBYPASSPHRASE(@PassPhrase, @res_mob),
                        ENCRYPTBYPASSPHRASE(@PassPhrase, @temppassword),    -- REVIEW: reversible, not a real hash
                        @soc_id,
                        @res_cont_code);
                SET @NewUserId = SCOPE_IDENTITY();
                -- 9f. Link the new user to the caller's unit
                INSERT INTO dbo.Niv_Residents
                       (user_id, soc_id, unit_id, resident_type, relationship,
                        primary_contact_id, move_in_date, move_out_date, is_active,
                        mobile_number, email, towerid, floorid)
                VALUES (@NewUserId,
                        @soc_id,
                        @resunitid,
                        @ResidentTypeFamily,
                        @res_relation,
                        @uid,                                        -- caller is the primary contact
                        GETDATE(),
                        CAST(0 AS DATETIME),                         -- 1900-01-01 = "not moved out"
                        'A',
                        ENCRYPTBYPASSPHRASE(@PassPhrase, @res_mob),
                        ENCRYPTBYPASSPHRASE(@PassPhrase, @res_email),
                        @restowerid,
                        @resfloorid);
                SET @NewResidentId = SCOPE_IDENTITY();
                COMMIT TRANSACTION;
                SET @HttpStatusCode = 201;                           -- Created
            END
            ELSE
            BEGIN
                -- A lock or duplicate check failed: nothing was written, release locks.
                ROLLBACK TRANSACTION;
            END
        END
    END TRY
    BEGIN CATCH
        -----------------------------------------------------------------------
        -- 10. Error handling: roll back, log the real error, return a safe message
        -----------------------------------------------------------------------
        -- Capture error details FIRST: ERROR_*() functions are only valid inside
        -- CATCH and are reset by the next statement that raises an error.
        SET @ErrNumber   = ERROR_NUMBER();
        SET @ErrMessage  = ERROR_MESSAGE();
        SET @ErrLine     = ERROR_LINE();
        SET @ErrProcName = ISNULL(OBJECT_SCHEMA_NAME(@@PROCID) + N'.' + OBJECT_NAME(@@PROCID),
                                  N'USP_User_Add_Family');
        -- Roll back BEFORE logging, otherwise the log row would be rolled back too.
        -- XACT_STATE() = -1 (doomed) or 1 (open) both require the rollback.
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        -- Write the error to Niv_Error_Log (error_log_id is auto-increment).
        -- trace_id = @RequestId, the same GUID returned in the response meta.request_id,
        -- so support can find this row from the id the client reports.
        -- Own TRY/CATCH: a logging failure must never hide the original error.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@RequestId,
                    @ErrProcName,
                    @ErrNumber,
                    @ErrMessage,
                    @ErrLine,
                    GETDATE());
        END TRY
        BEGIN CATCH
            -- Ignore: nothing more can be done if the log table is unavailable.
        END CATCH
        SET @NewUserId     = NULL;
        SET @NewResidentId = NULL;
        SET @temppassword  = '';                 -- never return a password for a failed call
        IF @ErrNumber IN (2601, 2627)            -- unique index / constraint violation
        BEGIN
            SET @HttpStatusCode = 409;
            SET @ErrorCode      = 'DUPLICATE_RECORD';
            SET @ErrorField     = NULL;
            SET @Message        = 'The record already exists.';
        END
        ELSE
        BEGIN
            SET @HttpStatusCode = 500;
            SET @ErrorCode      = 'INTERNAL_ERROR';
            SET @ErrorField     = NULL;
            -- Never expose ERROR_MESSAGE() to the client; the client quotes
            -- meta.request_id to support, who look it up in Niv_Error_Log.trace_id.
            SET @Message        = 'An unexpected error occurred. Please try again later.';
        END
    END CATCH
    ---------------------------------------------------------------------------
    -- 11. Build the JSON response (single exit point)
    --     JSON_QUERY() stops SQL Server escaping the nested JSON as a string.
    ---------------------------------------------------------------------------
    SET @ResponseJson =
    (
        SELECT
            CAST(CASE WHEN @HttpStatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS [success],
            @HttpStatusCode                                                             AS [status],
            @Message                                                                    AS [message],
            -- "data": populated only on success
            JSON_QUERY(
                CASE WHEN @HttpStatusCode = 201 THEN
                    (
                        SELECT --@NewUserId                                         AS [user_id],
                               --@NewResidentId                                     AS [resident_id],
                               @res_name                                          AS [name],
                               @res_relation                                      AS [relationship],
                               @res_cont_code                                     AS [mobile_country_code],
                               @temppassword                                      AS [ResTempPAssword],
                               REPLICATE('*', LEN(@res_mob) - 4) + RIGHT(@res_mob, 4) AS [mobile_masked]
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                    )
                END
            ) AS [data],
            -- "error": populated only on failure
            JSON_QUERY(
                CASE WHEN @ErrorCode IS NOT NULL THEN
                    (
                        SELECT @ErrorCode  AS [code],
                               @ErrorField AS [field],
                               @Message    AS [detail]
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                    )
                END
            ) AS [error],
            -- "meta": correlation data for logging / support
            @RequestId            AS [meta.request_id],
            SYSDATETIMEOFFSET()   AS [meta.timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    -- http_status_code lets the API layer set the real HTTP status without parsing the JSON.
    SELECT @HttpStatusCode AS http_status_code,
           @ResponseJson   AS response_json;
END
GO
