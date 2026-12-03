/****** Object:  StoredProcedure [dbo].[USP_User_Pre_Approval_Cab]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-11-19
-- Modified:    2026-11-19 - Code review refraction
-- Modified:
-- Description: Creates a same-day cab pre-approval for the logged-in resident.
--              The caller supplies only the cab company, the vehicle number and
--              the expected arrival time. No OTP / QR is generated for cabs; the
--              security guard verifies the vehicle number at the gate.
--
--              Processing steps:
--                1. Trim / normalize and validate input parameters
--                2. Validate IP address format (IPv4 / IPv6)
--                3. Validate the user session token and resolve user + society
--                4. Validate society, resident and cab company
--                5. BEGIN TRAN -> take application lock -> duplicate check
--                   -> INSERT -> COMMIT
--                6. Any unexpected error -> ROLLBACK, log to Niv_Error_Log,
--                   return a generic HTTP 500 (internal details never leaked)
--
-- Parameters:
--   @user_token          VARCHAR(MAX)  Session / refresh token of the logged-in user
--   @ipadd               VARCHAR(MAX)  Client IP address (IPv4 or IPv6, max 45 chars)
--   @dinfo               VARCHAR(MAX)  Client device information
--   @cab_company_id      BIGINT        NIV_Cab_Company.cab_company_id (status = 'A')
--   @cab_vehicle_number  VARCHAR(250)  Cab registration number (stored upper-case,
--                                      spaces / hyphens removed, 4-20 chars, A-Z 0-9)
--   @cab_arrival_Time    TIME          Expected arrival time (00:00:00 is treated as "not supplied")
--   @guestcatid          BIGINT        Visitor category - must be 62 (Cab)
--
-- Returns:     Single-row, single-column JSON document (column name: response)
--
--   Success (HTTP 201):
--   {
--     "success": true,
--     "status": 201,
--     "message": "Cab pre-approval created successfully.",
--     "data": {
--       "cab_preapproved_id": 15,
--       "cab_company_id": 3,
--       "vehicle_number": "TS09AB1234",
--       "expected_date": "2026-11-19",
--       "expected_time": "18:30:00",
--       "approval_status": "S"
--     },
--     "error": null,
--     "meta": { "request_id": "<GUID>", "timestamp": "2026-11-19T12:30:00Z" }
--   }
--
--   Failure (HTTP 4xx / 5xx):
--   {
--     "success": false,
--     "status": 400,
--     "message": "Cab vehicle number is required.",
--     "data": null,
--     "error": { "code": "CAB_VEHICLE_NUMBER_REQUIRED", "field": "cab_vehicle_number",
--                "detail": "Cab vehicle number is required." },
--     "meta": { "request_id": "<GUID>", "timestamp": "..." }
--   }
--
--   HTTP status codes used:
--     201 Created               - Pre-approval created
--     400 Bad Request           - Missing / malformed input
--     401 Unauthorized          - Token missing, invalid or session expired
--     404 Not Found             - Society, resident or cab company not found
--     409 Conflict              - Duplicate pre-approval / request already in progress
--     500 Internal Server Error - Unexpected failure (details in Niv_Error_Log by request_id)
--
-- Error codes:
--     TOKEN_REQUIRED, TOKEN_INVALID, SESSION_EXPIRED, IP_REQUIRED, IP_INVALID,
--     DEVICE_INFO_REQUIRED, CAB_COMPANY_REQUIRED, CAB_VEHICLE_NUMBER_REQUIRED,
--     CAB_VEHICLE_NUMBER_INVALID, CATEGORY_REQUIRED, CATEGORY_INVALID,
--     CAB_ARRIVAL_TIME_REQUIRED, SOCIETY_NOT_FOUND, RESIDENT_NOT_FOUND,
--     CAB_COMPANY_NOT_FOUND, CAB_ALREADY_SCHEDULED, REQUEST_IN_PROGRESS,
--     INTERNAL_ERROR
--
-- Change log:
--   2026-11-19  Venkata Ramana  Initial version.
--   2026-11-19  Venkata Ramana  Normalized version
--     BUG FIXES
--       1. Duplicate check was inverted (IF NOT EXISTS) - it blocked every first
--          request and allowed duplicates. Now IF EXISTS.
--       2. Duplicate check compared a DATE column with GETDATE() (datetime), so it
--          never matched. Now uses CAST(GETDATE() AS DATE).
--       3. Duplicate check compared cab_company (varchar) with @cab_company_id
--          (bigint). Now compares cab_company_id and also the vehicle number.
--       4. @cab_vehicle_number was defaulted to '00:00:00' (a time value copied
--          from another field), which made the "is null" check unreachable.
--          Now validated for empty / invalid / over-length values.
--       5. @cab_arrival_Time was not NULL-checked.
--       6. Validation errors overwrote each other (independent IF blocks). Now a
--          single ELSE IF chain / status checks so the FIRST error is returned.
--       7. Resident id was fetched with an inline sub-select (could return NULL or
--          more than one row). Now resolved once into @resid with a 404 if missing.
--       8. Removed leftover template line "SELECT <@Param1, sysname, @p1> ..."
--          which caused a syntax error and no response.
--       9. Removed duplicate cab company and duplicate category checks; the
--          unused constant (61) was replaced with the cab category (62).
--      10. Removed unused variables (@InviteCount, @FrequentDays, @PartyCount,
--          @ExpectedDate, @ExpectedTime, @RecurringDays, @otp, @RowsInserted).
--      11. NOLOCK removed from the duplicate check (dirty reads can miss a row
--          that is being inserted at the same time).
--      12. recurring_days was inserted as 0 into a VARCHAR column; now NULL.
--     STANDARDS
--       - Proper HTTP codes (400 / 401 / 404 / 409 / 500 / 201) instead of 401 everywhere
--       - JSON response envelope (success / status / message / data / error / meta)
--       - TRY...CATCH with explicit BEGIN TRAN / COMMIT / ROLLBACK (XACT_ABORT ON)
--       - Errors in CATCH are written to Niv_Error_Log (trace_id = meta.request_id)
--       - Application lock prevents duplicate rows from double-tap / retry requests
--       - Spelling and message corrections, consistent naming and indentation
-- =============================================
CREATE   PROCEDURE [dbo].[USP_User_Pre_Approval_Cab]
    @user_token         VARCHAR(MAX),
    @ipadd              VARCHAR(MAX),
    @dinfo              VARCHAR(MAX),
    @cab_company_id     BIGINT,
    @cab_vehicle_number VARCHAR(250),
    @cab_arrival_Time   TIME,
    @guestcatid         BIGINT
AS
BEGIN
    -- NOCOUNT prevents extra result sets; XACT_ABORT rolls back the whole
    -- transaction automatically on any run-time error.
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    -- -----------------------------------------------------------------
    -- Response variables
    -- -----------------------------------------------------------------
    DECLARE @HttpStatusCode     INT              = 201;                      -- 201 = created
    DECLARE @Message            VARCHAR(500)     = 'Cab pre-approval created successfully.';
    DECLARE @ErrorCode          VARCHAR(50)      = NULL;                     -- Machine-readable error code
    DECLARE @ErrorField         VARCHAR(50)      = NULL;                     -- Input field responsible
    DECLARE @RequestId          UNIQUEIDENTIFIER = NEWID();                  -- Correlation id (= Niv_Error_Log.trace_id)
    DECLARE @ResponseJson       NVARCHAR(MAX);
    DECLARE @DataJson           NVARCHAR(MAX)    = NULL;
    DECLARE @ErrorJson          NVARCHAR(MAX)    = NULL;
    -- -----------------------------------------------------------------
    -- Security / identity
    -- -----------------------------------------------------------------
    DECLARE @PassPhrase         VARCHAR(100)     = 'KTS';                    -- TODO: move to a secure store
    DECLARE @uid                BIGINT           = NULL;                     -- User id owning the validated session
    DECLARE @soc_id             BIGINT           = NULL;                     -- Society of the calling user
    DECLARE @resid              BIGINT           = NULL;                     -- Niv_Residents.residents_id
    -- -----------------------------------------------------------------
    -- Constants
    -- -----------------------------------------------------------------
    DECLARE @CabCategoryId      BIGINT           = 62;                       -- Visitor category handled by this procedure
    DECLARE @StatusScheduled    VARCHAR(20)      = 'S';                      -- Pre-approval status: Scheduled
    DECLARE @ValidityOneTime    VARCHAR(20)      = '1';                      -- validity_type: one-time (same day)
    -- -----------------------------------------------------------------
    -- Derived values
    -- -----------------------------------------------------------------
    DECLARE @ExpectedDate       DATE             = CAST(GETDATE() AS DATE);  -- Cab pre-approvals are for today
    DECLARE @NewPreApprovalId   BIGINT           = NULL;                     -- Identity of the inserted row
    -- -----------------------------------------------------------------
    -- IP validation helpers
    -- -----------------------------------------------------------------
    DECLARE @IsValidIP          BIT              = 0;                        -- 1 once the IP passes validation
    DECLARE @ColonCount         INT              = 0;                        -- Number of ':' in @ipadd
    DECLARE @DblColonCount      INT              = 0;                        -- Number of '::' (IPv6 compression)
    DECLARE @V6Left             VARCHAR(500);                                -- IPv6 text before '::'
    DECLARE @V6Right            VARCHAR(500);                                -- IPv6 text after '::'
    DECLARE @V6Pos              INT;                                         -- Position of '::'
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
        -- STEP 1: Trim / normalize input
        -- =============================================================
        SET @user_token         = LTRIM(RTRIM(ISNULL(@user_token, '')));
        SET @ipadd              = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo              = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        SET @cab_company_id     = ISNULL(@cab_company_id, 0);
        SET @guestcatid         = ISNULL(@guestcatid, 0);
        -- Vehicle number: upper-case, remove spaces and hyphens (e.g. "ts 09-ab 1234" -> "TS09AB1234")
        SET @cab_vehicle_number = UPPER(REPLACE(REPLACE(LTRIM(RTRIM(ISNULL(@cab_vehicle_number, ''))), ' ', ''), '-', ''));
        -- =============================================================
        -- STEP 2: Validate input (first failure wins)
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
        ELSE IF @cab_company_id <= 0
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'CAB_COMPANY_REQUIRED';
            SET @ErrorField     = 'cab_company_id';
            SET @Message        = 'Cab company is required.';
        END
        ELSE IF @cab_vehicle_number = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'CAB_VEHICLE_NUMBER_REQUIRED';
            SET @ErrorField     = 'cab_vehicle_number';
            SET @Message        = 'Cab vehicle number is required.';
        END
        ELSE IF LEN(@cab_vehicle_number) NOT BETWEEN 4 AND 20
             OR @cab_vehicle_number LIKE '%[^A-Z0-9]%' COLLATE Latin1_General_100_BIN2
        BEGIN
            -- Column is VARCHAR(20); only letters and digits are accepted after normalization.
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'CAB_VEHICLE_NUMBER_INVALID';
            SET @ErrorField     = 'cab_vehicle_number';
            SET @Message        = 'Cab vehicle number is invalid.';
        END
        ELSE IF @guestcatid = 0
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'CATEGORY_REQUIRED';
            SET @ErrorField     = 'guestcatid';
            SET @Message        = 'Category is required.';
        END
        ELSE IF @guestcatid <> @CabCategoryId
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'CATEGORY_INVALID';
            SET @ErrorField     = 'guestcatid';
            SET @Message        = 'Invalid category selection.';
        END
        ELSE IF @cab_arrival_Time IS NULL OR @cab_arrival_Time = '00:00:00'
        BEGIN
            -- Business rule carried over from the original code: 00:00:00 means "not supplied".
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'CAB_ARRIVAL_TIME_REQUIRED';
            SET @ErrorField     = 'cab_arrival_time';
            SET @Message        = 'Cab arrival time is required.';
        END
        -- =============================================================
        -- STEP 3: Validate IP address format (IPv4 / IPv6)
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
        -- STEP 4: Validate session token -> resolve user and society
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
        -- STEP 5: Validate society, resident and cab company
        -- =============================================================
        IF @HttpStatusCode = 201
        BEGIN
            IF NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Society_Registrations WITH (NOLOCK)
                           WHERE  soc_id   = @soc_id
                             AND  isactive = 'A')
            BEGIN
                SET @HttpStatusCode = 404;
                SET @ErrorCode      = 'SOCIETY_NOT_FOUND';
                SET @ErrorField     = 'soc_id';
                SET @Message        = 'Society not found.';
            END
        END
        IF @HttpStatusCode = 201
        BEGIN
            -- Resolve the resident once; reused for the duplicate check and the INSERT.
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
                SET @ErrorField     = NULL;
                SET @Message        = 'Resident not found.';
            END
        END
        IF @HttpStatusCode = 201
        BEGIN
            IF NOT EXISTS (SELECT 1
                           FROM   dbo.NIV_Cab_Company WITH (NOLOCK)
                           WHERE  cab_company_id = @cab_company_id
                             AND  status         = 'A')
            BEGIN
                SET @HttpStatusCode = 404;
                SET @ErrorCode      = 'CAB_COMPANY_NOT_FOUND';
                SET @ErrorField     = 'cab_company_id';
                SET @Message        = 'Cab company not found or inactive.';
            END
        END
        -- =============================================================
        -- STEP 6: Duplicate check + INSERT (single transaction)
        -- =============================================================
        IF @HttpStatusCode = 201
        BEGIN
            BEGIN TRANSACTION;
            -- Serialize concurrent requests for the same resident + vehicle so a
            -- double-tap / client retry cannot create two identical rows.
            SET @LockKey = N'USP_User_Pre_Approval_Cab:'
                         + CAST(@resid AS NVARCHAR(20)) + N':' + @cab_vehicle_number;
            EXEC @LockResult = sys.sp_getapplock
                    @Resource    = @LockKey,
                    @LockMode    = 'Exclusive',
                    @LockOwner   = 'Transaction',
                    @LockTimeout = 5000;                                    -- milliseconds
            IF @LockResult < 0
            BEGIN
                ROLLBACK TRANSACTION;
                SET @HttpStatusCode = 409;
                SET @ErrorCode      = 'REQUEST_IN_PROGRESS';
                SET @ErrorField     = NULL;
                SET @Message        = 'A similar request is already being processed. Please try again.';
            END
            ELSE IF EXISTS (SELECT 1
                            FROM   dbo.Niv_Operations_Visitors_Pre_Approvals_Cab
                            WHERE  resident_id     = @resid
                              AND  vehicle_number  = @cab_vehicle_number
                              AND  expected_date   = @ExpectedDate
                              AND  expected_time   = @cab_arrival_Time
                              AND  status          = @StatusScheduled)
            BEGIN
                ROLLBACK TRANSACTION;
                SET @HttpStatusCode = 409;
                SET @ErrorCode      = 'CAB_ALREADY_SCHEDULED';
                SET @ErrorField     = NULL;
                SET @Message        = 'Pre-approval is already scheduled for this cab.';
            END
            ELSE
            BEGIN
                INSERT INTO dbo.Niv_Operations_Visitors_Pre_Approvals_Cab
                (
                    resident_id,
                    cab_company_id,
                    vehicle_number,
                    expected_date,
                    expected_time,
                    validity_type,
                    recurring_days,
                    status,
                    updated_on
                )
                VALUES
                (
                    @resid,                     -- resident_id
                    @cab_company_id,            -- cab_company_id
                    @cab_vehicle_number,        -- vehicle_number (normalized)
                    @ExpectedDate,              -- expected_date (today)
                   CAST(@cab_arrival_Time as time),          -- expected_time
                    @ValidityOneTime,           -- validity_type
                    '1',                       -- recurring_days (not applicable for one-time)
                    @StatusScheduled,           -- status
                    GETDATE()                   -- updated_on
                );
                SET @NewPreApprovalId = SCOPE_IDENTITY();
                COMMIT TRANSACTION;
                -- Success payload
                SET @DataJson = (
                    SELECT --@NewPreApprovalId                          AS cab_preapproved_id,
                           --@cab_company_id                            AS cab_company_id,
                           --@cab_vehicle_number                        AS vehicle_number,
                           CONVERT(VARCHAR(10), @ExpectedDate, 23)    AS expected_date,
                           CONVERT(VARCHAR(8),  @cab_arrival_Time, 108) AS expected_time,
                           @StatusScheduled                           AS approval_status
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                );
            END
        END
    END TRY
    BEGIN CATCH
        -- Roll back anything still open (XACT_ABORT may already have doomed it).
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        SELECT @ErrNumber   = ERROR_NUMBER(),
               @ErrMessage  = ERROR_MESSAGE(),
               @ErrLine     = ERROR_LINE(),
               @ErrProcName = ISNULL(ERROR_PROCEDURE(), OBJECT_NAME(@@PROCID));
        -- Log the failure. A logging problem must never mask the response to the caller.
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
            -- Intentionally swallowed: nothing further can be done if logging fails.
        END CATCH
        -- Generic message only; internal details stay in Niv_Error_Log (look up by request_id).
        SET @DataJson       = NULL;
        SET @HttpStatusCode = 500;
        SET @ErrorCode      = 'INTERNAL_ERROR';
        SET @ErrorField     = NULL;
        SET @Message        = 'An unexpected error occurred. Please try again later.';
    END CATCH
    -- =================================================================
    -- STEP 7: Build the JSON response
    -- =================================================================
    IF @HttpStatusCode >= 400
    BEGIN
        SET @ErrorJson = (
            SELECT @ErrorCode  AS code,
                   @ErrorField AS field,
                   @Message    AS detail
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    SET @ResponseJson = (
        SELECT CAST(CASE WHEN @HttpStatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS [success],
               @HttpStatusCode                                                              AS [status],
               @Message                                                                     AS [message],
               JSON_QUERY(@DataJson)                                                        AS [data],
               JSON_QUERY(@ErrorJson)                                                       AS [error],
               CONVERT(VARCHAR(36), @RequestId)                                             AS [meta.request_id],
               CONVERT(VARCHAR(19), SYSUTCDATETIME(), 126) + 'Z'                            AS [meta.timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS response;
END
GO
