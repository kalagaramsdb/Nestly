/****** Object:  StoredProcedure [dbo].[USP_User_Pre_Approval]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 18-Nov-2026
-- Modified:    Venkata Ramana
-- Modified:    19-Nov-2026
-- Description: Creates a visitor pre-approval for the calling resident.
--              Supported approval types (@guest_approval_type):
--                QI = Quick Invite   : 1 guest, 1 row,  recurring_days = 1
--                FI = Frequent Invite: 1 guest, 1 row,  recurring_days = @guest_frequent_visitor_days (1-30)
--                PI = Party Invite   : 1-50 guests, N rows (one row per guest, taken from
--                                      @guest_list_json), ALL rows share the SAME OTP.
--                                      N must equal @guest_party_invite_number.
--
--              @guest_list_json format (required only for PI):
--                [ {"name":"Ravi","country_code":"+91","mobile":"9000000001"},
--                  {"name":"Sita","country_code":"+91","mobile":"9000000002"} ]
--
--              Flow: sanitise input -> validate input -> validate session / society /
--                    resident -> BEGIN TRAN -> app lock -> duplicate check -> insert -> COMMIT.
--              Any unexpected error: ROLLBACK, write to dbo.Niv_Error_Log, return HTTP 500.
--
-- Returns:     Single-row, single-column result set [response] holding JSON:
--              {
--                "success"    : true | false,
--                "status_code": 201 | 400 | 401 | 404 | 409 | 422 | 500,
--                "message"    : "Human readable message",
--                "data"       : { "otp_code", "approval_type", "expected_date", "expected_time",
--                                 "guests_created" }                  -- null on failure
--                "error"      : { "code", "field" }                   -- null on success
--                "meta"       : { "request_id", "timestamp" }
--              }
--              HTTP codes used:
--                201 Created                - pre-approval created
--                400 Bad Request            - missing / malformed parameter
--                401 Unauthorized           - token missing, invalid or session expired
--                404 Not Found              - society / resident not found
--                409 Conflict               - duplicate pre-approval / request already in progress
--                422 Unprocessable Entity   - well-formed but business-rule violation
--                500 Internal Server Error  - unexpected failure (logged in Niv_Error_Log)
--
-- Change log:
--   19-Nov-2026  Venkata Ramana
--     1. Added Party Invite (PI): up to 50 guests, one row per guest, shared OTP.
--     2. Added TRY/CATCH, BEGIN/COMMIT/ROLLBACK TRAN, SET XACT_ABORT ON and sp_getapplock.
--     3. Errors in CATCH are written to dbo.Niv_Error_Log (trace_id = response request_id).
--     4. Response replaced with a standard JSON envelope and proper HTTP status codes.
--     5. BUG FIX: removed undeclared variables (@cab_company_id, @cab_vehicle_number,
--                 @delivery_company_id, @delivery_person_name).
--     6. BUG FIX: removed leftover template line "SELECT <@Param1, sysname, @p1> ...".
--     7. BUG FIX: 'FI' block was nested inside an 'IF @guest_approval_type = ''QI''' block,
--                 so FI never inserted anything. QI / FI / PI now share one insert path.
--     8. BUG FIX: varchar parameters were compared directly with numbers
--                 (@guest_party_invite_number > 50, @guest_frequent_visitor_days > 30);
--                 now converted with TRY_CAST and range-checked.
--     9. BUG FIX: a later validation (society / country / resident) overwrote an earlier
--                 error; every step is now guarded by @HttpStatusCode and stops at first error.
--    10. BUG FIX: "@guest_approval_type is null" was unreachable (already ISNULL-ed) and
--                 reused the GUEST_ARRIVAL_TIME error code; approval type is now whitelisted.
--    11. BUG FIX: country-code validation ran for every category; now runs per guest.
--    12. BUG FIX: success message said "Family member added successfully."
--    13. BUG FIX: @resid was not safe when no resident row existed; now uses TOP (1) + NULL check.
--    14. BUG FIX: validation errors returned 401; now 400 / 422 as appropriate.
--    15. Unused variables removed (family-member / IPv6 leftovers, @dinfo is only validated).
--    16. Spelling corrected: guset -> guest, arival -> arrival, frquent -> frequent,
--                 "Cahnge" -> "Change". NOTE: parameter names @guset_mob_number and
--                 @guest_arival_time are now @guest_mob_number and @guest_arrival_time;
--                 update the calling application accordingly.
--    17. Added optional parameter @guest_list_json (default NULL) for PI.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_User_Pre_Approval]
    @user_token                     VARCHAR(MAX),
    @ipadd                          VARCHAR(MAX),
    @dinfo                          VARCHAR(MAX),
    @guestcatid                     BIGINT,
    @guestname                      VARCHAR(100),               -- QI / FI only
    @guest_cont_code                VARCHAR(20),                -- QI / FI only
    @guest_mob_number               VARCHAR(50),                -- QI / FI only
    @cab_Guest_delivery_arrival_time TIME,
    @guest_approval_type            VARCHAR(50),                -- QI | FI | PI
    @guest_party_invite_number      VARCHAR(30),                -- PI: number of guests (1-50)
    @guest_frequent_visitor_days    VARCHAR(30),                -- FI: number of days (1-30)
    @guest_arrival_time             DATETIME,
    @guest_list_json                NVARCHAR(MAX) = NULL        -- PI: JSON array of guests
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;      -- any run-time error doses the transaction and jumps to CATCH
    ---------------------------------------------------------------------------
    -- 1. Variables
    ---------------------------------------------------------------------------
    -- Response
    DECLARE @HttpStatusCode     INT              = 200;
    DECLARE @Message            VARCHAR(500)     = 'Pre-approval created successfully.';
    DECLARE @ErrorCode          VARCHAR(50)      = NULL;     -- Machine-readable error code
    DECLARE @ErrorField         VARCHAR(50)      = NULL;     -- Input field responsible
    DECLARE @RequestId          UNIQUEIDENTIFIER = NEWID();  -- Correlation id (= Niv_Error_Log.trace_id)
    DECLARE @ResponseJson       NVARCHAR(MAX);
    DECLARE @DataJson           NVARCHAR(MAX)    = NULL;
    DECLARE @ErrorJson          NVARCHAR(MAX)    = NULL;
    -- Security / identity
    DECLARE @PassPhrase         VARCHAR(100)     = 'KTS';    -- TODO: move to a secure store
    DECLARE @uid                BIGINT           = NULL;     -- User id owning the validated session
    DECLARE @soc_id             BIGINT           = NULL;     -- Society of the calling user
    DECLARE @resid              BIGINT           = NULL;     -- Niv_Residents.residents_id
    -- Constants
    DECLARE @GuestCategoryVisitor INT            = 61;       -- Visitor category handled by this procedure
    -- Parsed / derived input
    DECLARE @InviteCount        INT              = NULL;     -- @guest_party_invite_number as INT
    DECLARE @FrequentDays       INT              = NULL;     -- @guest_frequent_visitor_days as INT
    DECLARE @PartyCount         INT              = 0;        -- Guests supplied / rows to insert
    DECLARE @ExpectedDate       DATE;
    DECLARE @ExpectedTime       TIME;
    DECLARE @RecurringDays      VARCHAR(30);
    DECLARE @otp                VARCHAR(10)      = NULL;     -- One OTP shared by every row of the request
    DECLARE @RowsInserted       INT              = 0;
    -- IP validation helpers
    DECLARE @IsValidIP          BIT              = 0;        -- 1 once the IP passes validation
    DECLARE @ColonCount         INT              = 0;        -- Number of ':' in @ipadd
    DECLARE @DblColonCount      INT              = 0;        -- Number of '::' (IPv6 compression)
    DECLARE @V6Left             VARCHAR(500);                -- IPv6 text before '::'
    DECLARE @V6Right            VARCHAR(500);                -- IPv6 text after '::'
    DECLARE @V6Pos              INT;                         -- Position of '::'
    -- Concurrency helpers (application lock)
    DECLARE @LockKey            NVARCHAR(255);
    DECLARE @LockResult         INT;
    -- Error details captured in CATCH (written to Niv_Error_Log)
    DECLARE @ErrNumber          INT;
    DECLARE @ErrMessage         NVARCHAR(4000);
    DECLARE @ErrLine            INT;
    DECLARE @ErrProcName        NVARCHAR(400);
    -- Staging table: one row per guest that will become one pre-approval row
    DECLARE @PartyGuests TABLE
    (
        seq          INT IDENTITY(1, 1) PRIMARY KEY,
        guest_name   VARCHAR(4000),
        country_code VARCHAR(4000),
        mobile       VARCHAR(4000)
    );
    BEGIN TRY
        -----------------------------------------------------------------------
        -- 2. Sanitise input (NULL -> default, trim)
        -----------------------------------------------------------------------
        SET @user_token                  = LTRIM(RTRIM(ISNULL(@user_token, '')));
        SET @ipadd                       = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo                       = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        SET @guestcatid                  = ISNULL(@guestcatid, 0);
        SET @guestname                   = LTRIM(RTRIM(ISNULL(@guestname, '')));
        SET @guest_cont_code             = LTRIM(RTRIM(ISNULL(@guest_cont_code, '')));
        SET @guest_mob_number            = LTRIM(RTRIM(ISNULL(@guest_mob_number, '')));
        SET @guest_approval_type         = UPPER(LTRIM(RTRIM(ISNULL(@guest_approval_type, ''))));
        SET @guest_party_invite_number   = LTRIM(RTRIM(ISNULL(@guest_party_invite_number, '')));
        SET @guest_frequent_visitor_days = LTRIM(RTRIM(ISNULL(@guest_frequent_visitor_days, '')));
        SET @guest_list_json             = LTRIM(RTRIM(ISNULL(@guest_list_json, N'')));
        SET @cab_Guest_delivery_arrival_time = ISNULL(@cab_Guest_delivery_arrival_time, '00:00:00');
        SET @guest_arrival_time          = ISNULL(@guest_arrival_time, GETDATE());
        SET @ExpectedDate = CAST(@guest_arrival_time AS DATE);
        SET @ExpectedTime = @cab_Guest_delivery_arrival_time;
        -----------------------------------------------------------------------
        -- 3. Basic request validation (first failure wins)
        -----------------------------------------------------------------------
        IF @user_token = ''
        BEGIN
            SET @HttpStatusCode = 401;
            SET @ErrorCode      = 'TOKEN_REQUIRED';
            SET @ErrorField     = 'user_token';
            SET @Message        = 'Authentication token is required.';
        END
        ELSE IF LEN(@user_token) > 4000
        BEGIN
            -- Oversized tokens can never match a stored session; reject before any decryption.
            SET @HttpStatusCode = 401;
            SET @ErrorCode      = 'TOKEN_INVALID';
            SET @ErrorField     = 'user_token';
            SET @Message        = 'Authentication token is invalid.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'IP_REQUIRED';
            SET @ErrorField     = 'ipadd';
            SET @Message        = 'IP address is required.';
        END
        ELSE IF LEN(@ipadd) > 45
        BEGIN
            -- Longest valid textual IPv6 address is 45 characters; reject early so
            -- oversized input never reaches the string-splitting logic.
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'IP_INVALID';
            SET @ErrorField     = 'ipadd';
            SET @Message        = 'IP address is invalid.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'DEVICE_INFO_REQUIRED';
            SET @ErrorField     = 'dinfo';
            SET @Message        = 'Device information is required.';
        END
        ELSE IF @guestcatid = 0
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'GUEST_CAT_ID_REQUIRED';
            SET @ErrorField     = 'guestcatid';
            SET @Message        = 'Select the type of visitor.';
        END
        ELSE IF @guestcatid <> @GuestCategoryVisitor
        BEGIN
            -- Only the visitor category (61) is implemented by this procedure.
            SET @HttpStatusCode = 422;
            SET @ErrorCode      = 'GUEST_CAT_ID_UNSUPPORTED';
            SET @ErrorField     = 'guestcatid';
            SET @Message        = 'Visitor type is not supported.';
        END
        ELSE IF @guest_approval_type NOT IN ('QI', 'FI', 'PI')
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'GUEST_APPROVAL_TYPE_INVALID';
            SET @ErrorField     = 'guest_approval_type';
            SET @Message        = 'Approval type must be QI, FI or PI.';
        END
        -----------------------------------------------------------------------
        -- 4. IP address format validation (IPv4 / IPv6)
        -----------------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SET @ColonCount = LEN(@ipadd) - LEN(REPLACE(@ipadd, ':', ''));
            IF @ipadd LIKE '%.%' AND @ColonCount = 0
            BEGIN
                -- Candidate IPv4: exactly 4 octets, digits and dots only, each octet
                -- 0-255 with no leading zeros. Empty octets fail the LEN = 0 test.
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
                -- Candidate IPv6: hex digits and colons only, at most one "::", each group
                -- 1-4 hex characters, exactly 8 groups when uncompressed or at most 7 explicit
                -- groups when compressed. IPv4-mapped and zone-id formats are not accepted.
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
        -- 5. Guest validation and loading of @PartyGuests (one row per guest)
        --    QI / FI : the single guest from the scalar parameters
        --    PI      : all guests from @guest_list_json
        -----------------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            IF @guest_approval_type IN ('QI', 'FI')
            BEGIN
                IF @guestname = ''
                BEGIN
                    SET @HttpStatusCode = 400;
                    SET @ErrorCode      = 'GUEST_NAME_REQUIRED';
                    SET @ErrorField     = 'guestname';
                    SET @Message        = 'Enter guest name.';
                END
                ELSE IF @guest_cont_code = ''
                BEGIN
                    SET @HttpStatusCode = 400;
                    SET @ErrorCode      = 'GUEST_COUNTRY_CODE_REQUIRED';
                    SET @ErrorField     = 'guest_cont_code';
                    SET @Message        = 'Enter guest country code.';
                END
                ELSE IF @guest_mob_number = ''
                BEGIN
                    SET @HttpStatusCode = 400;
                    SET @ErrorCode      = 'GUEST_MOBILE_REQUIRED';
                    SET @ErrorField     = 'guest_mob_number';
                    SET @Message        = 'Enter guest mobile number.';
                END
                ELSE IF @guest_approval_type = 'FI'
                BEGIN
                    SET @FrequentDays = TRY_CAST(@guest_frequent_visitor_days AS INT);
                    IF @guest_frequent_visitor_days = ''
                    BEGIN
                        SET @HttpStatusCode = 400;
                        SET @ErrorCode      = 'GUEST_FREQUENT_DAYS_REQUIRED';
                        SET @ErrorField     = 'guest_frequent_visitor_days';
                        SET @Message        = 'Enter frequent visitor log days.';
                    END
                    ELSE IF @FrequentDays IS NULL OR @FrequentDays < 1 OR @FrequentDays > 30
                    BEGIN
                        SET @HttpStatusCode = 422;
                        SET @ErrorCode      = 'GUEST_FREQUENT_DAYS_INVALID';
                        SET @ErrorField     = 'guest_frequent_visitor_days';
                        SET @Message        = 'Frequent visitor days must be between 1 and 30.';
                    END
                END
                IF @HttpStatusCode = 200
                BEGIN
                    INSERT INTO @PartyGuests (guest_name, country_code, mobile)
                    VALUES (@guestname, @guest_cont_code, @guest_mob_number);
                END
            END
            ELSE
            BEGIN
                -- Party Invite (PI)
                SET @InviteCount = TRY_CAST(@guest_party_invite_number AS INT);
                IF @guest_party_invite_number = ''
                BEGIN
                    SET @HttpStatusCode = 400;
                    SET @ErrorCode      = 'GUEST_PARTY_INVITE_NUMBER_REQUIRED';
                    SET @ErrorField     = 'guest_party_invite_number';
                    SET @Message        = 'Enter number of guests.';
                END
                ELSE IF @InviteCount IS NULL OR @InviteCount < 1 OR @InviteCount > 50
                BEGIN
                    SET @HttpStatusCode = 422;
                    SET @ErrorCode      = 'GUEST_PARTY_INVITE_NUMBER_INVALID';
                    SET @ErrorField     = 'guest_party_invite_number';
                    SET @Message        = 'Number of guests must be between 1 and 50.';
                END
                ELSE IF @guest_list_json = N'' OR ISJSON(@guest_list_json) = 0
                BEGIN
                    SET @HttpStatusCode = 400;
                    SET @ErrorCode      = 'GUEST_LIST_INVALID';
                    SET @ErrorField     = 'guest_list_json';
                    SET @Message        = 'Guest list must be a valid JSON array of name, country code and mobile.';
                END
                ELSE
                BEGIN
                    INSERT INTO @PartyGuests (guest_name, country_code, mobile)
                    SELECT LTRIM(RTRIM(ISNULL(j.guest_name, ''))),
                           LTRIM(RTRIM(ISNULL(j.country_code, ''))),
                           LTRIM(RTRIM(ISNULL(j.mobile, '')))
                    FROM   OPENJSON(@guest_list_json)
                           WITH (
                               guest_name   VARCHAR(4000) '$.name',
                               country_code VARCHAR(4000) '$.country_code',
                               mobile       VARCHAR(4000) '$.mobile'
                           ) AS j;
                    SELECT @PartyCount = COUNT(*) FROM @PartyGuests;
                    IF @PartyCount = 0
                    BEGIN
                        SET @HttpStatusCode = 400;
                        SET @ErrorCode      = 'GUEST_LIST_EMPTY';
                        SET @ErrorField     = 'guest_list_json';
                        SET @Message        = 'Guest list is empty.';
                    END
                    ELSE IF @PartyCount > 50
                    BEGIN
                        SET @HttpStatusCode = 422;
                        SET @ErrorCode      = 'GUEST_LIST_TOO_LARGE';
                        SET @ErrorField     = 'guest_list_json';
                        SET @Message        = 'Maximum 50 guests are allowed.';
                    END
                    ELSE IF @PartyCount <> @InviteCount
                    BEGIN
                        SET @HttpStatusCode = 422;
                        SET @ErrorCode      = 'GUEST_COUNT_MISMATCH';
                        SET @ErrorField     = 'guest_party_invite_number';
                        SET @Message        = 'Number of guests does not match the guest list.';
                    END
                    ELSE IF EXISTS (SELECT 1 FROM @PartyGuests
                                    WHERE guest_name = '' OR LEN(guest_name) > 100)
                    BEGIN
                        SET @HttpStatusCode = 422;
                        SET @ErrorCode      = 'GUEST_NAME_INVALID';
                        SET @ErrorField     = 'guest_list_json';
                        SET @Message        = 'Every guest needs a name of up to 100 characters.';
                    END
                    ELSE IF EXISTS (SELECT 1 FROM @PartyGuests
                                    WHERE country_code = '' OR LEN(country_code) > 20)
                    BEGIN
                        SET @HttpStatusCode = 422;
                        SET @ErrorCode      = 'GUEST_COUNTRY_CODE_INVALID';
                        SET @ErrorField     = 'guest_list_json';
                        SET @Message        = 'Every guest needs a country code of up to 20 characters.';
                    END
                    ELSE IF EXISTS (SELECT 1 FROM @PartyGuests
                                    WHERE mobile = '' OR LEN(mobile) > 50)
                    BEGIN
                        SET @HttpStatusCode = 422;
                        SET @ErrorCode      = 'GUEST_MOBILE_INVALID';
                        SET @ErrorField     = 'guest_list_json';
                        SET @Message        = 'Every guest needs a mobile number of up to 50 characters.';
                    END
                    ELSE IF EXISTS (SELECT 1 FROM @PartyGuests
                                    GROUP BY country_code, mobile
                                    HAVING COUNT(*) > 1)
                    BEGIN
                        SET @HttpStatusCode = 422;
                        SET @ErrorCode      = 'GUEST_LIST_DUPLICATE';
                        SET @ErrorField     = 'guest_list_json';
                        SET @Message        = 'The guest list contains the same mobile number more than once.';
                    END
                END
            END
        END
        -----------------------------------------------------------------------
        -- 6. Session, society, country and resident validation
        -----------------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @uid    = us.userid,
                   @soc_id = us.soc_id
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
        IF @HttpStatusCode = 200
        BEGIN
            IF NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Society_Registrations WITH (NOLOCK)
                           WHERE  soc_id = @soc_id
                             AND  isactive = 'A')
            BEGIN
                SET @HttpStatusCode = 404;
                SET @ErrorCode      = 'SOCIETY_NOT_FOUND';
                SET @ErrorField     = 'soc_id';
                SET @Message        = 'Society not found.';
            END
        END
        IF @HttpStatusCode = 200
        BEGIN
            -- Every distinct country code supplied must exist and be active
            IF EXISTS (SELECT 1
                       FROM   @PartyGuests AS g
                       WHERE  NOT EXISTS (SELECT 1
                                          FROM   dbo.Niv_Country_List AS c WITH (NOLOCK)
                                          WHERE  c.country_code = g.country_code
                                            AND  c.status = 'A'))
            BEGIN
                SET @HttpStatusCode = 422;
                SET @ErrorCode      = 'COUNTRY_NOT_FOUND';
                SET @ErrorField     = CASE WHEN @guest_approval_type = 'PI' THEN 'guest_list_json' ELSE 'guest_cont_code' END;
                SET @Message        = 'Invalid country details.';
            END
        END
        IF @HttpStatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @resid = r.residents_id
            FROM   dbo.Niv_Residents AS r WITH (NOLOCK)
            WHERE  r.user_id   = @uid
              AND  r.is_active = 'A'
            ORDER BY r.residents_id;
            IF @resid IS NULL
            BEGIN
                SET @HttpStatusCode = 404;
                SET @ErrorCode      = 'RESIDENT_NOT_FOUND';
                SET @ErrorField     = 'resident_id';
                SET @Message        = 'Invalid user details.';
            END
        END
        -----------------------------------------------------------------------
        -- 7. Create the pre-approval(s) inside one transaction
        -----------------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            -- QI / PI recur for 1 day; FI recurs for the requested number of days
            SET @RecurringDays = CASE WHEN @guest_approval_type = 'FI'
                                      THEN CAST(@FrequentDays AS VARCHAR(30))
                                      ELSE '1'
                                 END;
            BEGIN TRANSACTION;
            -- Serialise concurrent requests of the same resident for the same date so two
            -- parallel calls cannot both pass the duplicate check.
            SET @LockKey = N'USP_User_Pre_Approval:' + CAST(@resid AS NVARCHAR(20))
                         + N':' + CONVERT(NVARCHAR(10), @ExpectedDate, 120);
            EXEC @LockResult = sys.sp_getapplock
                 @Resource    = @LockKey,
                 @LockMode    = 'Exclusive',
                 @LockOwner   = 'Transaction',
                 @LockTimeout = 5000;
            IF @LockResult < 0
            BEGIN
                ROLLBACK TRANSACTION;
                SET @HttpStatusCode = 409;
                SET @ErrorCode      = 'REQUEST_IN_PROGRESS';
                SET @ErrorField     = NULL;
                SET @Message        = 'Another request is in progress. Please try again.';
            END
            ELSE IF EXISTS (SELECT 1
                            FROM   dbo.Niv_Operations_Visitors_Pre_Approvals AS pa WITH (UPDLOCK, HOLDLOCK)
                                   INNER JOIN @PartyGuests AS g
                                           ON g.mobile       = pa.visitor_mobile
                                          AND g.country_code = pa.visitor_mobile_country_code
                            WHERE  pa.resident_id   = @resid
                              AND  pa.expected_date = @ExpectedDate
                              AND  pa.status        = 'S')
            BEGIN
                ROLLBACK TRANSACTION;
                SET @HttpStatusCode = 409;
                SET @ErrorCode      = 'PRE_APPROVAL_EXISTS';
                SET @ErrorField     = 'guest_mob_number';
                SET @Message        = 'Pre-approval is already created for the guest.';
            END
            ELSE
            BEGIN
                -- One OTP for the whole request: every guest row of a party invite shares it
                SET @otp = dbo.FN_Generate_OTP_Visitor_PreApproval();
                INSERT INTO dbo.Niv_Operations_Visitors_Pre_Approvals
                (
                    resident_id,
                    visitor_name,
                    visitor_mobile_country_code,
                    visitor_mobile,
                    cat_id,
                    expected_date,
                    expected_time,
                    validity_type,
                    recurring_days,
                    otp_code,
                    qr_code_token,
                    status,
                    created_on,
                    updated_on
                )
                SELECT @resid,
                       CAST(g.guest_name   AS VARCHAR(100)),
                       CAST(g.country_code AS VARCHAR(20)),
                       CAST(g.mobile       AS VARCHAR(50)),
                       @guestcatid,
                       @ExpectedDate,
                       @ExpectedTime,
                       @guest_approval_type,
                       @RecurringDays,
                       @otp,
                       'https://quickchart.io/qr?text=' + CONVERT(VARCHAR(36), @otp) + '&size=300',
                       'S',
                       GETDATE(),
                       GETDATE()
                FROM   @PartyGuests AS g
                ORDER BY g.seq;
                SET @RowsInserted = @@ROWCOUNT;
                COMMIT TRANSACTION;
                SET @HttpStatusCode = 201;
                SET @Message        = CASE WHEN @RowsInserted = 1
                                           THEN 'Pre-approval created successfully.'
                                           ELSE 'Pre-approvals created successfully.'
                                      END;
                SET @DataJson = (SELECT @otp                  AS otp_code,
                                        'https://quickchart.io/qr?text=' + CONVERT(VARCHAR(36), @otp) + '&size=300' as QR_Code_Link,
                                        @guest_approval_type  AS approval_type,
                                        @ExpectedDate         AS expected_date,
                                        CONVERT(VARCHAR(8), @ExpectedTime, 108) AS expected_time,
                                        @RowsInserted         AS guests_created
                                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
            END
        END
    END TRY
    BEGIN CATCH
        -- Undo any open transaction first so the error log insert below is not rolled back
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @ErrNumber   = ERROR_NUMBER();
        SET @ErrMessage  = ERROR_MESSAGE();
        SET @ErrLine     = ERROR_LINE();
        SET @ErrProcName = ISNULL(ERROR_PROCEDURE(), OBJECT_NAME(@@PROCID));
        -- Generic message to the caller; internals are never leaked. Use request_id to find the log row.
        SET @HttpStatusCode = 500;
        SET @ErrorCode      = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField     = NULL;
        SET @Message        = 'An unexpected error occurred. Please try again later.';
        SET @DataJson       = NULL;
        -- Logging must never mask the original error
        BEGIN TRY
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
                @ErrProcName,
                @ErrNumber,
                @ErrMessage,
                @ErrLine,
                GETDATE()
            );
        END TRY
        BEGIN CATCH
            -- Intentionally empty: nothing more can be done if the log table is unavailable
        END CATCH
    END CATCH
    ---------------------------------------------------------------------------
    -- 8. Build and return the JSON response
    ---------------------------------------------------------------------------
    IF @HttpStatusCode >= 400
    BEGIN
        SET @ErrorJson = (SELECT @ErrorCode  AS code,
                                 @ErrorField AS field
                          FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES);
    END
    SET @ResponseJson =
    (
        SELECT CAST(CASE WHEN @HttpStatusCode < 400 THEN 1 ELSE 0 END AS BIT) AS success,
               @HttpStatusCode                                                 AS status_code,
               @Message                                                        AS message,
               JSON_QUERY(@DataJson)                                           AS data,
               JSON_QUERY(@ErrorJson)                                          AS error,
               JSON_QUERY((SELECT CAST(@RequestId AS VARCHAR(36))              AS request_id,
                                  CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z' AS [timestamp]
                           FOR JSON PATH, WITHOUT_ARRAY_WRAPPER))              AS meta
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS response;
END
GO
