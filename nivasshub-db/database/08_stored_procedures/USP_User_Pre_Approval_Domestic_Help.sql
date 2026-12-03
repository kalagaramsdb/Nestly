/****** Object:  StoredProcedure [dbo].[USP_User_Pre_Approval_Domestic_Help]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-11-19
-- Modified:    Venkata Ramana - 2026-11-19 - Refactor: bug fixes, JSON envelope, TRY/CATCH, error logging
-- Modified:
-- Description: Creates a same-day "Scheduled" visitor pre-approval for a domestic help
--              person on behalf of the resident that owns the supplied session token.
--
--              Processing order:
--                1. Normalise and validate input parameters (token, IP, device, company,
--                   person name, category, arrival time).
--                2. Validate the IP address format (IPv4 / IPv6).
--                3. Validate the session token and resolve user + society.
--                4. Validate society, resident and domestic help company.
--                5. Check for an existing identical pre-approval (fast path).
--                6. Inside a transaction: take an application lock, re-check for
--                   duplicates, insert the pre-approval and commit.
--                7. Any unexpected error is rolled back, written to Niv_Error_Log
--                   and returned as HTTP 500 with the trace id (request_id).
--
-- Parameters:
--   @user_token                   Session / refresh token issued at login (required)
--   @ipadd                        Client IPv4 / IPv6 address (required)
--   @dinfo                        Client device information (required)
--   @domestic_help_company_id     NIV_Domestic_Help_Company.Domestic_Help_Company_ID (required)
--   @domestic_help_person_name    Name of the domestic help person (required)
--   @arrival_time                 Expected arrival time, must be 00:00:01 - 22:59:59 (required)
--   @guestcatid                   Visitor category id, must be 64 (required)
--
-- Returns:     Single row, single column [response_json] holding a JSON envelope:
--              {
--                "success"     : true | false,
--                "status_code" : 201 | 400 | 401 | 403 | 404 | 409 | 500,
--                "message"     : "human readable message",
--                "request_id"  : "GUID - equals Niv_Error_Log.trace_id on HTTP 500",
--                "timestamp"   : "UTC ISO-8601",
--                "data"        : { ... } | null,
--                "error"       : { "code": "...", "message": "...", "field": "..." } | null
--              }
--
-- HTTP status codes used:
--   201 Created   - pre-approval created
--   400 Bad Request - missing / invalid input
--   401 Unauthorized - missing, invalid or expired token
--   403 Forbidden - society inactive / resident not found
--   404 Not Found - domestic help company not found or inactive
--   409 Conflict  - duplicate pre-approval, or identical request in progress
--   500 Internal Server Error - unexpected failure (logged to Niv_Error_Log)
--
-- Change log:
--   <date>       Venkata Ramana   Initial version (copied from delivery pre-approval).
--   2026-11-19   Venkata Ramana   - Added TRY/CATCH, explicit transaction, XACT_ABORT.
--                                 - Added error logging into Niv_Error_Log (trace_id based).
--                                 - Response replaced with a standard JSON envelope.
--                                 - FIX: duplicate check was inverted (NOT EXISTS) and
--                                   always rejected first-time requests with HTTP 409.
--                                 - FIX: duplicate check compared created_on = GETDATE(),
--                                   which can never match; the condition was removed.
--                                 - FIX: @ExpectedTime was current time + arrival seconds;
--                                   now arrival time + 1 hour (as per the original comment).
--                                 - FIX: @ExpectedTime computed only after validation
--                                   (it was computed while @arrival_time could be NULL).
--                                 - FIX: removed template line "SELECT <@Param1, sysname, @p1>"
--                                   (syntax error) and closed the unbalanced BEGIN/END blocks.
--                                 - FIX: error field referred to "delivery_company_id";
--                                   now "domestic_help_company_id".
--                                 - Removed NOLOCK hints from the duplicate checks
--                                   (dirty reads defeat the duplicate protection).
--                                 - Corrected wording copied from the delivery procedure
--                                   ("Delivery pre-approval" -> "Domestic help pre-approval").
--                                 - Corrected error code DOMESTIC_HELP_COMPANY_ID ->
--                                   DOMESTIC_HELP_COMPANY_REQUIRED.
--                                 - Normalised casing, indentation, aliases and schema prefix.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_User_Pre_Approval_Domestic_Help]
    @user_token                 VARCHAR(MAX),
    @ipadd                      VARCHAR(MAX),
    @dinfo                      VARCHAR(MAX),
    @domestic_help_company_id   BIGINT,
    @domestic_help_person_name  VARCHAR(250),
    @arrival_time               TIME,
    @guestcatid                 BIGINT
AS
BEGIN
    -- Prevent extra result sets from interfering with the single JSON result set.
    SET NOCOUNT ON;
    -- Any run-time error doom the transaction and jumps to CATCH (safe rollback).
    SET XACT_ABORT ON;
    -- -----------------------------------------------------------------
    -- Response variables
    -- -----------------------------------------------------------------
    DECLARE @HttpStatusCode     INT              = 201;                     -- 201 = Created
    DECLARE @Message            VARCHAR(500)     = 'Domestic help pre-approval created successfully.';
    DECLARE @ErrorCode          VARCHAR(50)      = NULL;                    -- Machine-readable error code
    DECLARE @ErrorField         VARCHAR(50)      = NULL;                    -- Input field responsible
    DECLARE @RequestId          UNIQUEIDENTIFIER = NEWID();                 -- Correlation id (= Niv_Error_Log.trace_id)
    DECLARE @DataJson           NVARCHAR(MAX)    = NULL;                    -- "data" node of the response
    DECLARE @ErrorJson          NVARCHAR(MAX)    = NULL;                    -- "error" node of the response
    DECLARE @ResponseJson       NVARCHAR(MAX)    = NULL;                    -- Final JSON envelope
    -- -----------------------------------------------------------------
    -- Security / identity
    -- -----------------------------------------------------------------
    DECLARE @PassPhrase         VARCHAR(100)     = 'KTS';                   -- TODO: move to a secure store (never hard-code)
    DECLARE @uid                BIGINT           = NULL;                    -- User id that owns the validated session
    DECLARE @soc_id             BIGINT           = NULL;                    -- Society of the calling user
    DECLARE @resid              BIGINT           = NULL;                    -- Niv_Residents.residents_id
    -- -----------------------------------------------------------------
    -- Constants
    -- -----------------------------------------------------------------
    DECLARE @DomesticHelpCategoryId BIGINT       = 64;                      -- Visitor category handled by this procedure
    DECLARE @StatusScheduled    VARCHAR(20)      = 'S';                     -- Pre-approval status: Scheduled
    DECLARE @ExpectedTimeOffsetHours INT         = 1;                       -- Expected time = arrival time + 1 hour
    -- -----------------------------------------------------------------
    -- Derived values
    -- -----------------------------------------------------------------
    DECLARE @Now                DATETIME         = GETDATE();               -- Single timestamp used for the whole call
    DECLARE @ExpectedDate       DATE             = CAST(GETDATE() AS DATE); -- Domestic help pre-approvals are for today
    DECLARE @ExpectedTime       TIME(0)          = NULL;                    -- Arrival time + 1 hour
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
    DECLARE @LockKey            NVARCHAR(255);                              -- sp_getapplock resource name
    DECLARE @LockResult         INT;                                        -- sp_getapplock return code
    -- -----------------------------------------------------------------
    -- Error details captured in CATCH (written to Niv_Error_Log)
    -- -----------------------------------------------------------------
    DECLARE @ErrNumber          INT;
    DECLARE @ErrMessage         NVARCHAR(4000);
    DECLARE @ErrLine            INT;
    DECLARE @ErrProcName        NVARCHAR(400);
    BEGIN TRY
        -- =============================================================
        -- STEP 1: Normalise input and validate required parameters
        -- =============================================================
        SET @user_token                = LTRIM(RTRIM(ISNULL(@user_token, '')));
        SET @ipadd                     = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo                     = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        SET @domestic_help_company_id  = ISNULL(@domestic_help_company_id, 0);
        SET @domestic_help_person_name = LTRIM(RTRIM(ISNULL(@domestic_help_person_name, '')));
        SET @guestcatid                = ISNULL(@guestcatid, 0);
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
        ELSE IF @domestic_help_company_id = 0
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'DOMESTIC_HELP_COMPANY_REQUIRED';
            SET @ErrorField     = 'domestic_help_company_id';
            SET @Message        = 'Domestic help company is required.';
        END
        ELSE IF @domestic_help_person_name = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'DOMESTIC_PERSON_NAME_REQUIRED';
            SET @ErrorField     = 'domestic_help_person_name';
            SET @Message        = 'Domestic help person name is required.';
        END
        ELSE IF @guestcatid = 0
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'CATEGORY_REQUIRED';
            SET @ErrorField     = 'guestcatid';
            SET @Message        = 'Category is required.';
        END
        ELSE IF @guestcatid <> @DomesticHelpCategoryId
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
            SET @ErrorCode      = 'ARRIVAL_TIME_REQUIRED';
            SET @ErrorField     = 'arrival_time';
            SET @Message        = 'Arrival time is required.';
        END
        ELSE IF @arrival_time >= '23:00:00'
        BEGIN
            -- Arrival time + 1 hour would wrap past midnight and land on the wrong day.
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'ARRIVAL_TIME_INVALID';
            SET @ErrorField     = 'arrival_time';
            SET @Message        = 'Arrival time must be earlier than 23:00.';
        END
        -- Derived only after validation so that a NULL arrival time is never used.
        -- (Cannot wrap past midnight because arrival time is guaranteed < 23:00.)
        IF @HttpStatusCode = 201
        BEGIN
            SET @ExpectedTime = DATEADD(HOUR, @ExpectedTimeOffsetHours, @arrival_time);
        END
        -- =============================================================
        -- STEP 2: Validate IP address format (IPv4 / IPv6)
        -- =============================================================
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
            -- The token may match either the session token or the refresh token of an
            -- active, unexpired session. The most recently expiring session wins.
            SELECT TOP (1)
                   @uid    = us.userid,
                   @soc_id = us.soc_id
            FROM   dbo.Niv_User_Sessions AS us
            WHERE  us.isactive   = 'A'
              AND  us.expires_on > @Now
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
        -- STEP 4: Validate society, resident and domestic help company
        -- =============================================================
        IF @HttpStatusCode = 201
        BEGIN
            IF NOT EXISTS (
                    SELECT 1
                    FROM   dbo.Niv_Society_Registrations AS sr
                    WHERE  sr.soc_id   = @soc_id
                      AND  sr.isactive = 'A'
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
                    FROM   dbo.NIV_Domestic_Help_Company AS dc
                    WHERE  dc.Domestic_Help_Company_ID = @domestic_help_company_id
                      AND  dc.status                   = 'A'
               )
            BEGIN
                SET @HttpStatusCode = 404;
                SET @ErrorCode      = 'DOMESTIC_HELP_COMPANY_NOT_FOUND';
                SET @ErrorField     = 'domestic_help_company_id';
                SET @Message        = 'Domestic help company not found or inactive.';
            END
        END
        -- =============================================================
        -- STEP 5: Duplicate check (fast path, outside the transaction)
        -- =============================================================
        IF @HttpStatusCode = 201
        BEGIN
            -- FIX: original used NOT EXISTS and also compared created_on = GETDATE().
            IF EXISTS (
                    SELECT 1
                    FROM   dbo.Niv_Operations_Visitors_Pre_Approvals_Domestic_Help AS pa
                    WHERE  pa.resident_id           = @resid
                      AND  pa.domestic_help_company = @domestic_help_company_id
                      AND  pa.person_name           = @domestic_help_person_name
                      AND  pa.expected_date         = @ExpectedDate
                      AND  pa.expected_time         = @ExpectedTime
                      AND  pa.status                = @StatusScheduled
               )
            BEGIN
                SET @HttpStatusCode = 409;
                SET @ErrorCode      = 'DOMESTIC_HELP_ALREADY_SCHEDULED';
                SET @ErrorField     = NULL;
                SET @Message        = 'Pre-approval is already scheduled for this domestic help.';
            END
        END
        -- =============================================================
        -- STEP 6: Lock, re-check and insert (transactional)
        -- =============================================================
        IF @HttpStatusCode = 201
        BEGIN
            BEGIN TRANSACTION;
            -- Serialise concurrent requests for the same resident + domestic help person so a
            -- double-tap / client retry cannot create two identical rows. The name is hashed
            -- because sp_getapplock resource names are limited to 255 characters.
            SET @LockKey = N'USP_User_Pre_Approval_Domestic_Help:'
                         + CAST(@resid AS NVARCHAR(20)) + N':'
                         + CONVERT(NVARCHAR(64), HASHBYTES('SHA2_256', @domestic_help_person_name), 2);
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
                -- Unexpected: raise it so CATCH rolls back, logs it and returns HTTP 500.
                THROW 50001, 'Unable to acquire the application lock.', 1;
            END
            ELSE IF EXISTS (
                    -- Re-check now that we own the lock (another request may have just committed).
                    SELECT 1
                    FROM   dbo.Niv_Operations_Visitors_Pre_Approvals_Domestic_Help AS pa
                    WHERE  pa.resident_id           = @resid
                      AND  pa.domestic_help_company = @domestic_help_company_id
                      AND  pa.person_name           = @domestic_help_person_name
                      AND  pa.expected_date         = @ExpectedDate
                      AND  pa.expected_time         = @ExpectedTime
                      AND  pa.status                = @StatusScheduled
               )
            BEGIN
                ROLLBACK TRANSACTION;
                SET @HttpStatusCode = 409;
                SET @ErrorCode      = 'DOMESTIC_HELP_ALREADY_SCHEDULED';
                SET @ErrorField     = NULL;
                SET @Message        = 'Pre-approval is already scheduled for this domestic help.';
            END
            ELSE
            BEGIN
                INSERT INTO dbo.Niv_Operations_Visitors_Pre_Approvals_Domestic_Help
                (
                    resident_id,
                    domestic_help_company,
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
                    @resid,                         -- resident_id
                    @domestic_help_company_id,      -- domestic_help_company
                    @domestic_help_person_name,     -- person_name
                    @guestcatid,                    -- cat_id
                    @ExpectedDate,                  -- expected_date
                    @ExpectedTime,                  -- expected_time
                    @StatusScheduled,               -- status
                    @Now,                           -- created_on
                    @Now                            -- updated_on
                );
                SET @NewPreApprovalId = SCOPE_IDENTITY();
                COMMIT TRANSACTION;
                -- Success payload ("data" node of the response)
                SET @DataJson = (
                    SELECT --@NewPreApprovalId                        AS pre_approval_id,
                           --@domestic_help_company_id                AS domestic_help_company_id,
                           --@domestic_help_person_name               AS domestic_help_person_name,
                           CONVERT(VARCHAR(10), @ExpectedDate, 23)  AS expected_date,
                           CONVERT(VARCHAR(8),  @ExpectedTime, 108) AS expected_time,
                           @StatusScheduled                         AS approval_status
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                );
            END
        END
    END TRY
    BEGIN CATCH
        -- Roll back anything still open (XACT_STATE = -1 means the transaction is doomed).
        IF XACT_STATE() <> 0
        BEGIN
            ROLLBACK TRANSACTION;
        END
        SET @ErrNumber   = ERROR_NUMBER();
        SET @ErrMessage  = ERROR_MESSAGE();
        SET @ErrLine     = ERROR_LINE();
        SET @ErrProcName = ISNULL(ERROR_PROCEDURE(), OBJECT_NAME(@@PROCID));
        -- Log the failure. A failure of the logging itself must never mask the original error.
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
            -- Intentionally swallowed: the caller still receives the HTTP 500 response below.
        END CATCH
        -- Never expose internal error details to the client; the request_id is the lookup key.
        SET @DataJson       = NULL;
        SET @HttpStatusCode = 500;
        SET @ErrorCode      = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField     = NULL;
        SET @Message        = 'An unexpected error occurred. Please contact support and quote the request id.';
    END CATCH
    -- =================================================================
    -- STEP 7: Build the JSON response envelope (single exit point)
    -- =================================================================
    IF @HttpStatusCode >= 400
    BEGIN
        SET @DataJson  = NULL;
        SET @ErrorJson = (
            SELECT @ErrorCode  AS code,
                   @Message    AS message,
                   @ErrorField AS field
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    SET @ResponseJson = (
        SELECT CAST(CASE WHEN @HttpStatusCode < 400 THEN 1 ELSE 0 END AS BIT)  AS success,
               @HttpStatusCode                                                 AS status_code,
               @Message                                                        AS message,
               CONVERT(VARCHAR(36), @RequestId)                                AS request_id,
               CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z'               AS [timestamp],
               JSON_QUERY(@DataJson)                                           AS data,
               JSON_QUERY(@ErrorJson)                                          AS error
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS response_json;
END
GO
