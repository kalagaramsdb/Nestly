/****** Object:  StoredProcedure [dbo].[USP_User_Pre_Approval_Delivery]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 19-NOV-2026
-- Modified:    Venkata Ramana - 19-NOV-2026
-- Modified:
-- Description: Creates a one-day delivery pre-approval for the resident that
--              owns the supplied session token.
--              Flow:
--                1. Trim / normalise inputs
--                2. Validate inputs (token, IP, device info, company, person, category, time)
--                3. Resolve user and society from the session token
--                4. Validate society, resident and delivery company
--                5. Take an application lock (prevents double-tap duplicates),
--                   check for an existing scheduled pre-approval, insert the row
--                6. Return a JSON response envelope
--              Any unexpected error is rolled back, written to dbo.Niv_Error_Log
--              (trace_id = request id returned to the caller) and returned as HTTP 500.
--
-- Parameters:
--   @user_token            Session token or refresh token of the caller
--   @ipadd                 Caller IP address (IPv4 or IPv6, max 45 characters)
--   @dinfo                 Caller device information
--   @delivery_company_id   NIV_Food_Delivery_Companies_List.food_delivery_company_id
--   @delivery_person_name  Name of the delivery person
--   @arrival_time          Expected arrival time today (00:00:00 = "not supplied")
--   @guestcatid            Visitor category; must be 63 (Delivery)
--
-- Returns:     Single-row, single-column result set named [response] containing JSON:
--              {
--                "success"    : true | false,
--                "statusCode" : 201 | 400 | 401 | 403 | 404 | 409 | 500,
--                "message"    : "human readable message",
--                "requestId"  : "GUID - correlates with Niv_Error_Log.trace_id",
--                "timestamp"  : "ISO-8601 UTC",
--                "data"       : { ... } | null,          -- populated on success
--                "error"      : { "code", "field", "message" } | null
--              }
--
-- HTTP status codes used:
--   201 Created               pre-approval created
--   400 Bad Request           missing / invalid input
--   401 Unauthorized          missing, invalid or expired session token
--   403 Forbidden             user has no active society / resident mapping
--   404 Not Found             delivery company not found or inactive
--   409 Conflict              duplicate pre-approval or request already in progress
--   500 Internal Server Error unexpected failure (details only in Niv_Error_Log)
--
-- Change log:
--   19-NOV-2026  Venkata Ramana  Initial rewrite from the cab pre-approval template. Changes:
--     1. Added TRY...CATCH with BEGIN / COMMIT / ROLLBACK TRANSACTION and
--        SET XACT_ABORT ON.
--     2. CATCH block now writes to dbo.Niv_Error_Log (trace_id, procedure_name,
--        error_number, error_message, error_line, created_on). Logging failures
--        are swallowed so they can never hide the original error.
--     3. BUG: removed leftover SSMS template line
--        "SELECT <@Param1, sysname, @p1>, <@Param2, sysname, @p2>" (syntax error).
--     4. BUG: undeclared variable @cab_arrival_Time replaced with @arrival_time.
--     5. BUG: duplicate check compared created_on / expected_date (date-time and
--        date columns) with GETDATE() using "=", which can essentially never match.
--        It now compares expected_date with today's DATE value.
--     6. BUG: expected_date was inserted from GETDATE(); now uses @ExpectedDate.
--     7. BUG: sp_getapplock resource contained the full person name (up to 250
--        chars) and could exceed the 255 character limit; the name is now hashed.
--        The comment also referred to a "vehicle" (copy/paste from cab procedure).
--     8. BUG: DATEADD(HOUR, 1, @arrival_time) wraps past midnight for times
--        23:00 or later; such arrival times are now rejected (400).
--     9. BUG: no response was ever returned; a JSON envelope is now produced.
--    10. HTTP codes corrected: validation failures that returned 401 (company,
--        person name) now return 400; missing society / resident returns 403;
--        company not found returns 404; duplicates / lock timeouts return 409.
--    11. Removed WITH (NOLOCK) (dirty reads on security data and on the duplicate
--        check) and the unnecessary ROWLOCK hint.
--    12. Messages and codes referring to "cab" corrected to "delivery";
--        error codes renamed for clarity (DELIVERY_COMPANY_REQUIRED,
--        DELIVERY_PERSON_NAME_REQUIRED); spelling corrected.
--    13. Removed unused variables (@ValidityOneTime) and the unused @ErrorJson
--        string concatenation; response is built with FOR JSON.
--    14. Normalised casing, indentation, object names (dbo. prefix) and the
--        structure into numbered steps.
--
-- Notes / open items:
--    - @PassPhrase is hard-coded (TODO: move to a secure store).
--    - STRING_SPLIT requires database compatibility level 130 or higher.
--    - The stored expected_time is arrival time + 1 hour (original business rule).
-- =============================================
CREATE   PROCEDURE [dbo].[USP_User_Pre_Approval_Delivery]
    @user_token             VARCHAR(MAX),
    @ipadd                  VARCHAR(MAX),
    @dinfo                  VARCHAR(MAX),
    @delivery_company_id    BIGINT,
    @delivery_person_name   VARCHAR(250),
    @arrival_time           TIME,
    @guestcatid             BIGINT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;      -- any run-time error dooms the transaction; CATCH rolls it back
    -- -----------------------------------------------------------------
    -- Response variables
    -- -----------------------------------------------------------------
    DECLARE @HttpStatusCode     INT              = 201;                     -- 201 = Created
    DECLARE @Message            VARCHAR(500)     = 'Delivery pre-approval created successfully.';
    DECLARE @ErrorCode          VARCHAR(50)      = NULL;                    -- Machine-readable error code
    DECLARE @ErrorField         VARCHAR(50)      = NULL;                    -- Input field responsible
    DECLARE @RequestId          UNIQUEIDENTIFIER = NEWID();                 -- Correlation id (= Niv_Error_Log.trace_id)
    DECLARE @DataJson           NVARCHAR(MAX)    = NULL;                    -- "data" node of the response
    DECLARE @ErrorJson          NVARCHAR(MAX)    = NULL;                    -- "error" node of the response
    DECLARE @ResponseJson       NVARCHAR(MAX)    = NULL;                    -- Final JSON envelope
    -- -----------------------------------------------------------------
    -- Security / identity
    -- -----------------------------------------------------------------
    DECLARE @PassPhrase         VARCHAR(100)     = 'KTS';                   -- TODO: move to a secure store
    DECLARE @uid                BIGINT           = NULL;                    -- User id that owns the validated session
    DECLARE @soc_id             BIGINT           = NULL;                    -- Society of the calling user
    DECLARE @resid              BIGINT           = NULL;                    -- Niv_Residents.residents_id
    -- -----------------------------------------------------------------
    -- Constants
    -- -----------------------------------------------------------------
    DECLARE @DeliveryCategoryId BIGINT           = 63;                      -- Visitor category handled by this procedure
    DECLARE @StatusScheduled    VARCHAR(20)      = 'S';                     -- Pre-approval status: Scheduled
    DECLARE @NotUpdatedOn       DATETIME         = CAST(0 AS DATETIME);     -- 1900-01-01 = "never updated" (legacy convention)
    -- -----------------------------------------------------------------
    -- Derived values
    -- -----------------------------------------------------------------
    DECLARE @ExpectedDate       DATE             = CAST(GETDATE() AS DATE); -- Delivery pre-approvals are for today
    DECLARE @ExpectedTime       TIME             = NULL;                    -- Arrival time + 1 hour
    DECLARE @NewPreApprovalId   BIGINT           = NULL;                    -- Identity of the inserted row
    -- -----------------------------------------------------------------
    -- IP validation helpers
    -- -----------------------------------------------------------------
    DECLARE @IsValidIP          BIT              = 0;                       -- 1 once the IP passes validation
    DECLARE @ColonCount         INT              = 0;                       -- Number of ':' in @ipadd
    DECLARE @DblColonCount      INT              = 0;                       -- Number of '::' (IPv6 compression)
    DECLARE @V6Left             VARCHAR(500);                               -- IPv6 text before '::'
    DECLARE @V6Right            VARCHAR(500);                               -- IPv6 text after '::'
    DECLARE @V6Pos              INT;                                        -- Position of '::'
    -- -----------------------------------------------------------------
    -- Concurrency helpers (application lock)
    -- -----------------------------------------------------------------
    DECLARE @LockKey            NVARCHAR(255);
    DECLARE @LockResult         INT;
    -- -----------------------------------------------------------------
    -- Error details captured in CATCH (written to Niv_Error_Log)
    -- -----------------------------------------------------------------
    DECLARE @ErrNumber          INT;
    DECLARE @ErrMessage         NVARCHAR(4000);
    DECLARE @ErrLine            INT;
    DECLARE @ErrProcName        NVARCHAR(400);
    BEGIN TRY
        -- =============================================================
        -- STEP 1: Normalise inputs
        -- =============================================================
        SET @user_token           = LTRIM(RTRIM(ISNULL(@user_token, '')));
        SET @ipadd                = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo                = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        SET @delivery_company_id  = ISNULL(@delivery_company_id, 0);
        SET @delivery_person_name = LTRIM(RTRIM(ISNULL(@delivery_person_name, '')));
        SET @guestcatid           = ISNULL(@guestcatid, 0);
        -- =============================================================
        -- STEP 2: Validate inputs (first failure wins)
        -- =============================================================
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
        ELSE IF @delivery_company_id = 0
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'DELIVERY_COMPANY_REQUIRED';
            SET @ErrorField     = 'delivery_company_id';
            SET @Message        = 'Delivery company is required.';
        END
        ELSE IF @delivery_person_name = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'DELIVERY_PERSON_NAME_REQUIRED';
            SET @ErrorField     = 'delivery_person_name';
            SET @Message        = 'Delivery person name is required.';
        END
        ELSE IF @guestcatid = 0
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'CATEGORY_REQUIRED';
            SET @ErrorField     = 'guestcatid';
            SET @Message        = 'Category is required.';
        END
        ELSE IF @guestcatid <> @DeliveryCategoryId
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'CATEGORY_INVALID';
            SET @ErrorField     = 'guestcatid';
            SET @Message        = 'Invalid category selection.';
        END
        ELSE IF @arrival_time IS NULL OR @arrival_time = '00:00:00'
        BEGIN
            -- Business rule carried over from the original code: 00:00:00 means "not supplied".
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'DELIVERY_ARRIVAL_TIME_REQUIRED';
            SET @ErrorField     = 'arrival_time';
            SET @Message        = 'Delivery arrival time is required.';
        END
        ELSE IF @arrival_time >= '23:00:00'
        BEGIN
            -- Arrival time + 1 hour would wrap past midnight and land on the wrong day.
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'DELIVERY_ARRIVAL_TIME_INVALID';
            SET @ErrorField     = 'arrival_time';
            SET @Message        = 'Delivery arrival time must be earlier than 23:00.';
        END
        -- -------------------------------------------------------------
        -- IP address format validation (IPv4 / IPv6)
        -- -------------------------------------------------------------
        IF @HttpStatusCode = 201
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
        -- =============================================================
        -- STEP 3: Validate session token -> resolve user and society
        -- =============================================================
        IF @HttpStatusCode = 201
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
        -- =============================================================
        -- STEP 4: Validate society, resident and delivery company
        -- =============================================================
        IF @HttpStatusCode = 201
        BEGIN
            IF NOT EXISTS (
                    SELECT 1
                    FROM   dbo.Niv_Society_Registrations
                    WHERE  soc_id   = @soc_id
                      AND  isactive = 'A'
               )
            BEGIN
                SET @HttpStatusCode = 403;
                SET @ErrorCode      = 'SOCIETY_NOT_FOUND';
                SET @ErrorField     = NULL;
                SET @Message        = 'Society not found or inactive.';
            END
        END
        IF @HttpStatusCode = 201
        BEGIN
            -- Resolve the resident once; reused for the lock key, duplicate check and INSERT.
            SELECT TOP (1)
                   @resid = r.residents_id
            FROM   dbo.Niv_Residents AS r
            WHERE  r.user_id   = @uid
              AND  r.is_active = 'A'
            ORDER BY r.residents_id;
            IF @resid IS NULL
            BEGIN
                SET @HttpStatusCode = 403;
                SET @ErrorCode      = 'RESIDENT_NOT_FOUND';
                SET @ErrorField     = NULL;
                SET @Message        = 'Resident not found.';
            END
        END
        IF @HttpStatusCode = 201
        BEGIN
            IF NOT EXISTS (
                    SELECT 1
                    FROM   dbo.NIV_Food_Delivery_Companies_List
                    WHERE  food_delivery_company_id = @delivery_company_id
                      AND  status                   = 'A'
               )
            BEGIN
                SET @HttpStatusCode = 404;
                SET @ErrorCode      = 'DELIVERY_COMPANY_NOT_FOUND';
                SET @ErrorField     = 'delivery_company_id';
                SET @Message        = 'Delivery company not found or inactive.';
            END
        END
        -- =============================================================
        -- STEP 5: Lock, duplicate check and INSERT (single transaction)
        -- =============================================================
        IF @HttpStatusCode = 201
        BEGIN
            SET @ExpectedTime = DATEADD(
                                        SECOND,
                                        DATEDIFF(SECOND, '00:00:00', @arrival_time),
                                        GETDATE()
                                    );
            BEGIN TRANSACTION;
            -- Serialise concurrent requests for the same resident + delivery person so a
            -- double-tap / client retry cannot create two identical rows. The name is hashed
            -- because sp_getapplock resource names are limited to 255 characters.
            SET @LockKey = N'USP_User_Pre_Approval_Delivery:'
                         + CAST(@resid AS NVARCHAR(20)) + N':'
                         + CONVERT(NVARCHAR(64), HASHBYTES('SHA2_256', @delivery_person_name), 2);
            EXEC @LockResult = sys.sp_getapplock
                    @Resource    = @LockKey,
                    @LockMode    = 'Exclusive',
                    @LockOwner   = 'Transaction',
                    @LockTimeout = 5000;                                    -- milliseconds
            IF @LockResult = -1
            BEGIN
                -- Timed out waiting for the lock: another identical request is running.
                ROLLBACK TRANSACTION;
                SET @HttpStatusCode = 409;
                SET @ErrorCode      = 'REQUEST_IN_PROGRESS';
                SET @ErrorField     = NULL;
                SET @Message        = 'A similar request is already being processed. Please try again.';
            END
            ELSE IF @LockResult < 0
            BEGIN
                -- -2 = cancelled, -3 = deadlock victim, -999 = parameter / call error.
                -- Unexpected: raise it so CATCH logs it and returns HTTP 500.
                THROW 50001, 'Unable to acquire the application lock.', 1;
            END
            ELSE IF EXISTS (
                    SELECT 1
                    FROM   dbo.Niv_Operations_Visitors_Pre_Approvals_Delivery
                    WHERE  resident_id      = @resid
                      AND  delivery_company = @delivery_company_id
                      AND  person_name      = @delivery_person_name
                      AND  status           = @StatusScheduled
                      AND  expected_date    = @ExpectedDate
                      AND  expected_time    = @ExpectedTime
               )
            BEGIN
                ROLLBACK TRANSACTION;
                SET @HttpStatusCode = 409;
                SET @ErrorCode      = 'DELIVERY_ALREADY_SCHEDULED';
                SET @ErrorField     = NULL;
                SET @Message        = 'Pre-approval is already scheduled for this delivery.';
            END
            ELSE
            BEGIN
                INSERT INTO dbo.Niv_Operations_Visitors_Pre_Approvals_Delivery
                (
                    resident_id,
                    delivery_company,
                    person_name,
                    cat_id,
                    expected_date,
                    expected_time,
                    status,
                    created_on,
                    updated_on
                )
                VALUES
                (
                    @resid,
                    @delivery_company_id,
                    @delivery_person_name,
                    @guestcatid,
                    @ExpectedDate,
                    @ExpectedTime,
                    @StatusScheduled,
                    GETDATE(),
                    @NotUpdatedOn
                );
                SET @NewPreApprovalId = SCOPE_IDENTITY();
                COMMIT TRANSACTION;
                -- Success payload ("data" node of the response)
                SET @DataJson = (
                    SELECT --@NewPreApprovalId                           AS delivery_preapproval_id,
                           --@delivery_company_id                        AS delivery_company_id,
                           --@delivery_person_name                       AS delivery_person_name,
                           CONVERT(VARCHAR(10), @ExpectedDate, 23)     AS expected_date,
                           CONVERT(VARCHAR(8),  @ExpectedTime, 108)    AS expected_time,
                           @StatusScheduled                            AS approval_status
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                );
            END
        END
    END TRY
    BEGIN CATCH
        -- Capture the error details first, before anything else can overwrite them.
        SET @ErrNumber   = ERROR_NUMBER();
        SET @ErrMessage  = ERROR_MESSAGE();
        SET @ErrLine     = ERROR_LINE();
        SET @ErrProcName = ISNULL(ERROR_PROCEDURE(), OBJECT_NAME(@@PROCID));
        -- Undo any partial work (also releases the application lock).
        IF @@TRANCOUNT > 0
        BEGIN
            ROLLBACK TRANSACTION;
        END
        -- Persist the error. A failure while logging must never mask the original error.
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
            -- Intentionally empty: nothing more can be done if the log table is unavailable.
            SET @ErrLine = @ErrLine;
        END CATCH
        -- Generic message for the caller; internal details stay in Niv_Error_Log.
        SET @DataJson       = NULL;
        SET @HttpStatusCode = 500;
        SET @ErrorCode      = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField     = NULL;
        SET @Message        = 'An unexpected error occurred. Please try again later.';
    END CATCH
    -- =================================================================
    -- STEP 6: Build and return the JSON response envelope
    -- =================================================================
    IF @HttpStatusCode >= 400
    BEGIN
        SET @ErrorJson = (
            SELECT @ErrorCode  AS code,
                   @ErrorField AS field,
                   @Message    AS message
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    SET @ResponseJson = (
        SELECT CAST(CASE WHEN @HttpStatusCode < 400 THEN 1 ELSE 0 END AS BIT)       AS success,
               @HttpStatusCode                                                      AS statusCode,
               @Message                                                             AS message,
               CONVERT(VARCHAR(36), @RequestId)                                     AS requestId,
               CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z'                    AS [timestamp],
               JSON_QUERY(@DataJson)                                                AS data,
               JSON_QUERY(@ErrorJson)                                               AS error
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS response;
END
GO
