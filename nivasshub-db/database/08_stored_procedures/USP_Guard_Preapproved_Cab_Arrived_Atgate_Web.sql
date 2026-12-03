/****** Object:  StoredProcedure [dbo].[USP_Guard_Preapproved_Cab_Arrived_Atgate_Web]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
/* =============================================================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  2026-11-21 - Venkata Ramana
-- Modified:     2026-11-21 - Venkata Ramana : Refactor: JSON response, TRY/CATCH, transaction,
--                            error logging, bug fixes (see Change log)
-- Modified:     2026-11-26 - Venkata Ramana : FCM tokens of the unit's residents collected inside
--                            the transaction and returned in the response; normalisation fixes
--                            and missing END fix (see Change log 19 - 29)
--
-- Description:  Called by the guard app when a pre-approved cab arrives at the
--               gate. The procedure:
--                 1. Validates and normalises the input parameters.
--                 2. Validates the caller's IP address (IPv4 / IPv6).
--                 3. Validates the guard session token.
--                 4. Confirms the guard profile is active and on duty (gate).
--                 5. Loads the cab pre-approval and validates the resident,
--                    date, status, cab company and vehicle number.
--                 6. In ONE transaction:
--                      a. Moves the pre-approval status  S (Scheduled) -> INP
--                      b. Inserts the visitor record (driver photo, cab photo)
--                      c. Inserts the visitor entry log
--                      d. Collects the active FCM tokens of the unit's residents
--                         (no token = nobody can be notified = whole arrival is
--                         rolled back)
--                 7. Returns a JSON envelope (see Returns).
--               Any unexpected error is rolled back, written to Niv_Error_Log
--               and returned to the caller as a generic HTTP 500 + trace id.
--
-- Parameters:   @guardtoken          Encrypted guard session token
--               @ipadd               Caller IP address (IPv4 or IPv6)
--               @dinfo               Caller device information
--               @cab_preapproved_id  Id of the cab pre-approval
--               @cab_pic             Photo of the cab        (binary)
--               @cab_driver_pic      Photo of the cab driver (binary)
--               @cab_company_id      Cab company id selected by the guard
--               @cab_vehicle_number  Vehicle number read by the guard
--
-- Returns:      Single row, single column [response_json]:
--               {
--                 "success": true | false,
--                 "status":  200 | 400 | 401 | 403 | 404 | 409 | 500,
--                 "message": "Human readable message",
--                 "data":    { visitorId, entryLogId, cabPreApprovedId,
--                              gateId, entryTime, status,
--                              fcmTokens: [ { fcm_token, device_platform,
--                                             dinfo, ipadd } ] }  | null,
--                 "error":   { code, field, message }        | null,
--                 "meta":    { traceId, procedure, timestamp }
--               }
--
-- HTTP codes:   200 OK                    - cab marked as arrived
--               400 Bad Request           - missing / malformed input
--               401 Unauthorized          - invalid / expired session
--               403 Forbidden             - guard inactive / not on duty
--               404 Not Found             - pre-approval or resident missing
--               409 Conflict              - state conflict (already in/out,
--                                           wrong date, details mismatch,
--                                           no FCM token to notify)
--               500 Internal Server Error - unexpected failure (logged)
--
-- Change log:
--   [2026-11-21] 1. Removed leftover template line
--                   "SELECT <@Param1, sysname, @p1>, ..." (syntax error).
--                2. Added SET XACT_ABORT ON and a real BEGIN TRAN / COMMIT.
--                   Original called ROLLBACK without any open transaction.
--                3. Wrapped logic in TRY/CATCH; errors are written to
--                   dbo.Niv_Error_Log (rollback happens BEFORE logging).
--                4. @NewVisitorId was never populated, so the entry log got a
--                   NULL visitor_id. Now set with SCOPE_IDENTITY().
--                5. @VisitorName was never populated (NULL visitor_name).
--                   Now defaults to 'Cab Driver'.
--                6. Entry log vehicle_number was hard-coded 'N.A.'; now stores
--                   the verified cab vehicle number.
--                7. Cab company / vehicle checks were an IF ... ELSE IF chain
--                   that still ran when an earlier error was set, overwriting
--                   the first error. Each check is now guarded by
--                   @HttpStatus IS NULL (first failure wins).
--                8. Validation for @cab_pic reported ErrorField
--                   'cab_driver_pic'; corrected to 'cab_pic'.
--                9. Vehicle mismatch used the field name as ErrorCode; now
--                   'CAB_VEHICLE_MISMATCH'.
--               10. Vehicle number comparison ignores case, spaces, '-' and '.'
--                   (MH12AB1234 = mh 12-ab 1234).
--               11. NULL @ExpectedDate passed the "scheduled for today" check
--                   (NULL <> date is UNKNOWN). Now handled explicitly.
--               12. Added DATALENGTH check so empty binary photos are rejected.
--               13. Pre-approval lookup no longer uses NOLOCK (dirty read on a
--                   row that is about to be updated).
--               14. Removed unused variables (@VisitorMobile*, @ValidityType,
--                   @Purpose, @expectedtime, ...).
--               15. Response replaced with a standard JSON envelope
--                   (success / status / message / data / error / meta).
--               16. HTTP codes tidied: invalid IP is now 400 (was 422).
--               17. Spelling / grammar corrected in messages and comments
--                   (e.g. "details is required" -> "details are required").
--               18. Copy-pasted comments ("guest already in or out") corrected.
--   [2026-11-26] 19. FCM: added @FcmTokens table variable and step 13d - collects
--                   active FCM tokens of ALL active residents of the unit
--                   (Niv_FCM_Device_Tokens joined to Niv_Residents by unit_id).
--                20. FCM: if the unit has no active token the whole arrival
--                   (status update + visitor + entry log) is rolled back and
--                   409 'FCM_TOKEN' is returned. COMMIT now happens only after
--                   the token check passes.
--                21. FCM: tokens are returned in the response as
--                   data.fcmTokens (@FcmJson was built but never returned).
--                22. FCM: empty / blank tokens are now ignored; previously a
--                   blank token counted as "notifiable" and skipped the check.
--                23. BUG: the FCM refactor left one END missing (IF @HttpStatus
--                   IS NULL block of step 13 was never closed -> procedure
--                   would not compile). Block structure fixed.
--                24. BUG: response status was hard-coded 'IN' while the DB
--                   rows are written with 'INP'. Single @ArrivedStatus
--                   constant ('INP') is now used for the update, the inserts
--                   and the response; header/comments corrected (S -> INP).
--                25. NORMALISATION: text inputs now also strip TAB / CR / LF
--                   (LTRIM/RTRIM only removes spaces). Token is only
--                   space-trimmed so its content is never altered.
--                26. NORMALISATION: vehicle number key is now built by removing
--                   EVERY non-alphanumeric character (spaces, '-', '.', '_',
--                   '/', NBSP, ...) and upper-casing; the old REPLACE chain
--                   covered only space, '-' and '.'.
--                27. NORMALISATION: key is computed in step 1 (before
--                   validation). A value such as '---' or '. .' used to pass
--                   the "not empty" check and then matched an empty stored
--                   number; it is now rejected with 400.
--                28. NORMALISATION: visitor and entry-log rows now store the
--                   canonical vehicle key (e.g. MH12AB1234) instead of the raw
--                   guard-typed text, so later searches / matching are
--                   consistent.
--                29. Comment typo "8d" corrected to "13d".
-- =============================================================================
*/
CREATE   PROCEDURE [dbo].[USP_Guard_Preapproved_Cab_Arrived_Atgate_Web]
    @guardtoken         VARCHAR(MAX),
    @ipadd              VARCHAR(100),
    @dinfo              VARCHAR(100),
    @cab_preapproved_id BIGINT,
    @cab_pic            VARBINARY(MAX),
    @cab_driver_pic     VARBINARY(MAX),
    @cab_company_id     BIGINT,
    @cab_vehicle_number VARCHAR(50)
AS
BEGIN
    -- Suppress "rows affected" messages so only our JSON result set is returned.
    SET NOCOUNT ON;
    -- Any run-time error doubles as a transaction-doomed error -> CATCH rolls back.
    SET XACT_ABORT ON;
    ---------------------------------------------------------------------------
    -- Constants / configuration
    ---------------------------------------------------------------------------
    DECLARE @PassPhrase      VARCHAR(100) = 'KTS';  -- Passphrase used to decrypt stored session tokens
    DECLARE @GuestCategoryId INT          = 62;     -- Visitor category id for "GUEST"
    DECLARE @VisitorName     VARCHAR(100) = 'Cab Driver'; -- Placeholder name: driver name is not captured at the gate
    DECLARE @ArrivedStatus   VARCHAR(10)  = 'INP';  -- Status after arrival (waiting for resident approval)
    ---------------------------------------------------------------------------
    -- Response / tracing
    -- @HttpStatus = NULL means "no outcome yet": every step runs only while it
    -- is still NULL, so the FIRST failure is the one returned to the caller.
    ---------------------------------------------------------------------------
    DECLARE @TraceId      UNIQUEIDENTIFIER = NEWID();
    DECLARE @ProcName     NVARCHAR(400)    = QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    DECLARE @HttpStatus   INT              = NULL;
    DECLARE @ErrorCode    VARCHAR(50)      = NULL;  -- Machine-readable error identifier
    DECLARE @ErrorField   VARCHAR(50)      = NULL;  -- Offending input, when applicable
    DECLARE @Message      NVARCHAR(500)    = NULL;  -- Human-readable message
    DECLARE @DataJson     NVARCHAR(MAX)    = NULL;
    DECLARE @ErrorJson    NVARCHAR(MAX)    = NULL;
    DECLARE @MetaJson     NVARCHAR(MAX)    = NULL;
    DECLARE @ResponseJson NVARCHAR(MAX)    = NULL;
    ---------------------------------------------------------------------------
    -- Time (captured once so every step sees the same moment)
    ---------------------------------------------------------------------------
    DECLARE @Now         DATETIME = GETDATE();
    DECLARE @Today       DATE     = CAST(@Now AS DATE);
    DECLARE @CurrentTime TIME(0)  = CAST(@Now AS TIME(0));
    ---------------------------------------------------------------------------
    -- IP validation helpers
    ---------------------------------------------------------------------------
    DECLARE @IsValidIp     BIT          = 0;
    DECLARE @ColonCount    INT          = 0;
    DECLARE @DblColonCount INT          = 0;
    DECLARE @V6Left        VARCHAR(100) = NULL;
    DECLARE @V6Right       VARCHAR(100) = NULL;
    DECLARE @V6Pos         INT          = 0;
    ---------------------------------------------------------------------------
    -- FCM tokens of the unit's active residents (returned in the response)
    ---------------------------------------------------------------------------
    DECLARE @FcmJson NVARCHAR(MAX) = NULL;
    DECLARE @FcmTokens TABLE
    (
        user_id          BIGINT,
        token_id         BIGINT,
        fcm_token        VARCHAR(900),
        device_platform  VARCHAR(500),
        dinfo            VARCHAR(500),
        ipadd            VARCHAR(500)
    );
    ---------------------------------------------------------------------------
    -- Session / guard / duty details
    ---------------------------------------------------------------------------
    DECLARE @FnErrorCode INT          = NULL;
    DECLARE @FnErrorMsg  VARCHAR(200) = NULL;
    DECLARE @VendorId    BIGINT       = 0;
    DECLARE @SocietyId   BIGINT       = 0;
    DECLARE @StaffId     BIGINT       = 0;
    DECLARE @GateId      BIGINT       = 0;
    ---------------------------------------------------------------------------
    -- Pre-approval / resident / visitor details
    ---------------------------------------------------------------------------
    DECLARE @PreApprovalId     BIGINT       = 0;
    DECLARE @ResidentId        BIGINT       = NULL;
    DECLARE @UnitId            BIGINT       = NULL;
    DECLARE @ResidentFound     BIT          = 0;
    DECLARE @ExpectedDate      DATE         = NULL;
    DECLARE @PreApprovalStatus VARCHAR(10)  = NULL;
    DECLARE @StoredVehicleNo   VARCHAR(100) = NULL;  -- Vehicle number on the pre-approval
    DECLARE @StoredCompanyId   BIGINT       = 0;     -- Cab company on the pre-approval
    DECLARE @InputVehicleKey   VARCHAR(100) = NULL;  -- Canonical guard-entered vehicle number (A-Z, 0-9 only)
    DECLARE @StoredVehicleKey  VARCHAR(100) = NULL;  -- Canonical pre-approved vehicle number
    DECLARE @VehPos            INT          = 0;     -- Helper for stripping non-alphanumeric characters
    DECLARE @NewVisitorId      BIGINT       = NULL;
    DECLARE @NewEntryLogId     BIGINT       = NULL;
    DECLARE @RowsAffected      INT          = 0;
    ---------------------------------------------------------------------------
    -- Error capture (used by the CATCH block)
    ---------------------------------------------------------------------------
    DECLARE @ErrNumber  INT            = NULL;
    DECLARE @ErrMessage NVARCHAR(4000) = NULL;
    DECLARE @ErrLine    INT            = NULL;
    BEGIN TRY
        -----------------------------------------------------------------------
        -- Step 1: Normalise input
        --   * TAB / CR / LF are turned into spaces, then the text is trimmed
        --     (LTRIM/RTRIM alone removes spaces only).
        --   * The token is only space-trimmed so its content is never altered.
        --   * NULL numbers default to 0.
        --   * The vehicle number is reduced to its canonical key: upper case,
        --     letters and digits only.
        -----------------------------------------------------------------------
        SET @guardtoken         = LTRIM(RTRIM(ISNULL(@guardtoken, '')));
        SET @ipadd              = LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(ISNULL(@ipadd,              ''), CHAR(9), ' '), CHAR(10), ' '), CHAR(13), ' ')));
        SET @dinfo              = LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(ISNULL(@dinfo,              ''), CHAR(9), ' '), CHAR(10), ' '), CHAR(13), ' ')));
        SET @cab_vehicle_number = LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(ISNULL(@cab_vehicle_number, ''), CHAR(9), ' '), CHAR(10), ' '), CHAR(13), ' ')));
        SET @cab_preapproved_id = ISNULL(@cab_preapproved_id, 0);
        SET @cab_company_id     = ISNULL(@cab_company_id,     0);
        -- Canonical vehicle key (binary collation so the [^A-Z0-9] range is exact).
        SET @InputVehicleKey = UPPER(@cab_vehicle_number);
        SET @VehPos = PATINDEX('%[^A-Z0-9]%', @InputVehicleKey COLLATE Latin1_General_BIN);
        WHILE @VehPos > 0
        BEGIN
            SET @InputVehicleKey = STUFF(@InputVehicleKey, @VehPos, 1, '');
            SET @VehPos = PATINDEX('%[^A-Z0-9]%', @InputVehicleKey COLLATE Latin1_General_BIN);
        END
        -----------------------------------------------------------------------
        -- Step 2: Mandatory field validation (400 Bad Request)
        -----------------------------------------------------------------------
        IF @guardtoken = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'guardtoken';
            SET @Message    = N'Invalid session.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'ipadd';
            SET @Message    = N'Request declined. IP address is required.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'dinfo';
            SET @Message    = N'Request declined. Device information is required.';
        END
        ELSE IF @cab_preapproved_id = 0
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'cab_preapproved_id';
            SET @Message    = N'Cab pre-approval details are required.';
        END
        ELSE IF ISNULL(DATALENGTH(@cab_driver_pic), 0) = 0
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'cab_driver_pic';
            SET @Message    = N'Cab driver picture is required.';
        END
        ELSE IF ISNULL(DATALENGTH(@cab_pic), 0) = 0
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'cab_pic';
            SET @Message    = N'Cab picture is required.';
        END
        ELSE IF @cab_company_id = 0
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'cab_company_id';
            SET @Message    = N'Cab company details are required.';
        END
        ELSE IF @InputVehicleKey = ''                        -- Checks the canonical key, so '---' / '. .' are rejected too
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'cab_vehicle_number';
            SET @Message    = N'Enter the cab vehicle number.';
        END
        -----------------------------------------------------------------------
        -- Step 3: Validate the IP address format (400 Bad Request)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SET @ColonCount = LEN(@ipadd) - LEN(REPLACE(@ipadd, ':', ''));
            -- The longest valid textual IPv6 address is 45 characters.
            IF LEN(@ipadd) <= 45
            BEGIN
                IF @ipadd LIKE '%.%' AND @ColonCount = 0
                BEGIN
                    -- IPv4: exactly 3 dots, digits and dots only, four octets
                    -- of 1-3 digits, each 0-255, no leading zeros. Empty octets
                    -- (e.g. "1..2.3" or ".1.2.3") are caught by LEN(s.value) = 0.
                    IF  (LEN(@ipadd) - LEN(REPLACE(@ipadd, '.', ''))) = 3
                    AND @ipadd NOT LIKE '%[^0-9.]%'
                    AND NOT EXISTS (
                            SELECT 1
                            FROM   STRING_SPLIT(@ipadd, '.') AS s
                            WHERE  LEN(s.value) = 0
                               OR  LEN(s.value) > 3
                               OR  TRY_CAST(s.value AS INT) > 255
                               OR (LEN(s.value) > 1 AND LEFT(s.value, 1) = '0')
                        )
                    BEGIN
                        SET @IsValidIp = 1;
                    END
                END
                ELSE IF @ColonCount >= 2 AND @ipadd NOT LIKE '%.%'
                BEGIN
                    -- IPv6: hex digits and colons only, no ":::", at most one "::".
                    IF  @ipadd NOT LIKE '%[^0-9A-Fa-f:]%'
                    AND @ipadd NOT LIKE '%:::%'
                    BEGIN
                        SET @DblColonCount = (LEN(@ipadd) - LEN(REPLACE(@ipadd, '::', ''))) / 2;
                        IF @DblColonCount = 1
                        BEGIN
                            -- Compressed form: validate the text either side of "::".
                            SET @V6Pos   = CHARINDEX('::', @ipadd);
                            SET @V6Left  = LEFT(@ipadd, @V6Pos - 1);
                            SET @V6Right = SUBSTRING(@ipadd, @V6Pos + 2, LEN(@ipadd));
                            IF  @V6Left  NOT LIKE ':%'
                            AND @V6Left  NOT LIKE '%:'
                            AND @V6Right NOT LIKE ':%'
                            AND @V6Right NOT LIKE '%:'
                            AND (
                                    (SELECT COUNT(*) FROM STRING_SPLIT(@V6Left,  ':') AS s WHERE s.value <> '')
                                  + (SELECT COUNT(*) FROM STRING_SPLIT(@V6Right, ':') AS s WHERE s.value <> '')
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
                                SET @IsValidIp = 1;
                            END
                        END
                        ELSE IF @DblColonCount = 0
                        BEGIN
                            -- Full form: exactly 8 groups of 1-4 hex characters.
                            IF  @ipadd NOT LIKE ':%'
                            AND @ipadd NOT LIKE '%:'
                            AND (SELECT COUNT(*) FROM STRING_SPLIT(@ipadd, ':')) = 8
                            AND NOT EXISTS (
                                    SELECT 1
                                    FROM   STRING_SPLIT(@ipadd, ':') AS s
                                    WHERE  LEN(s.value) = 0
                                       OR  LEN(s.value) > 4
                                       OR  s.value LIKE '%[^0-9A-Fa-f]%'
                                )
                            BEGIN
                                SET @IsValidIp = 1;
                            END
                        END
                        -- @DblColonCount > 1 stays invalid: only one "::" is legal.
                    END
                END
            END
            IF @IsValidIp = 0
            BEGIN
                SET @HttpStatus = 400;
                SET @ErrorCode  = 'INVALID_IP_ADDRESS';
                SET @ErrorField = 'ipadd';
                SET @Message    = N'Request declined. Invalid IP address.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 4: Validate the guard session token (401 / 403)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT @VendorId    = v.VendorId,
                   @SocietyId   = v.SocId,
                   @FnErrorCode = v.ErrorCode,
                   @FnErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateVendorSession(@guardtoken, 'W', @PassPhrase, @Now) AS v;
            IF ISNULL(@FnErrorCode, 0) <> 200
            BEGIN
                SET @HttpStatus = CASE WHEN @FnErrorCode = 403 THEN 403 ELSE 401 END;
                SET @ErrorCode  = CASE WHEN @HttpStatus  = 403 THEN 'FORBIDDEN' ELSE 'UNAUTHORIZED' END;
                SET @ErrorField = 'guardtoken';
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
            END
        END
        -----------------------------------------------------------------------
        -- Step 5: Resolve the guard profile (403 Forbidden)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT TOP (1)
                   @StaffId = sd.staff_id
            FROM   Niv_Staff_Details AS sd WITH (NOLOCK)
            INNER JOIN Niv_Vendor    AS v  WITH (NOLOCK)
                    ON v.vendor_id = sd.vendor_id
            WHERE  sd.vendor_id      = @VendorId
              AND  sd.soc_id         = @SocietyId
              AND  sd.staff_type     = 'G'          -- G = Guard
              AND  sd.status         = 'A'          -- A = Active
              AND  v.contract_status = 'A'
            ORDER BY sd.staff_id;
            IF @StaffId = 0
            BEGIN
                SET @HttpStatus = 403;
                SET @ErrorCode  = 'GUARD_PROFILE_INACTIVE';
                SET @Message    = N'Guard profile is not in an active state.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 6: Confirm the guard is on duty and resolve the gate (403)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT TOP (1)
                   @GateId = drg.gate_id
            FROM   Niv_Duty_Roaster_Guard AS drg WITH (NOLOCK)
            WHERE  drg.soc_id   = @SocietyId
              AND  drg.staff_id = @StaffId
              AND  drg.status   = 'IN'               -- IN = currently on duty
            ORDER BY drg.gate_id;
            IF @GateId = 0
            BEGIN
                SET @HttpStatus = 403;
                SET @ErrorCode  = 'GUARD_NOT_IN_DUTY';
                SET @Message    = N'Guard is not on duty.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 7: Load the cab pre-approval (404 Not Found)
        -- NOTE: no NOLOCK here - this row is updated later in the same request.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT @PreApprovalId     = pa.cab_preapproved_id,
                   @ResidentId        = pa.resident_id,
                   @StoredVehicleNo   = pa.vehicle_number,
                   @ExpectedDate      = pa.expected_date,
                   @StoredCompanyId   = ISNULL(pa.cab_company_id, 0),
                   @PreApprovalStatus = pa.status
            FROM   Niv_Operations_Visitors_Pre_Approvals_Cab AS pa
            WHERE  pa.cab_preapproved_id = @cab_preapproved_id;
            IF @PreApprovalId = 0
            BEGIN
                SET @HttpStatus = 404;
                SET @ErrorCode  = 'PRE_APPROVAL_NOT_FOUND';
                SET @ErrorField = 'cab_preapproved_id';
                SET @Message    = N'Pre-approval not found.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 8: Resolve the host resident / unit (404 Not Found)
        -- TODO (recommended): also verify the pre-approval belongs to
        --      @SocietyId, so a guard cannot act on another society's record.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT @UnitId        = r.unit_id,
                   @ResidentFound = 1
            FROM   Niv_Residents AS r WITH (NOLOCK)
            WHERE  r.residents_id = @ResidentId
              AND  r.is_active    = 'A';
            IF @ResidentFound = 0
            BEGIN
                SET @HttpStatus = 404;
                SET @ErrorCode  = 'RESIDENT_NOT_FOUND';
                SET @Message    = N'Resident not found.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 9: Pre-approval must be scheduled for today (409 Conflict)
        -- ISNULL guards against a NULL expected date slipping through.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL AND ISNULL(@ExpectedDate, '19000101') <> @Today
        BEGIN
            SET @HttpStatus = 409;
            SET @ErrorCode  = 'PRE_APPROVAL_NOT_SCHEDULED_FOR_TODAY';
            SET @Message    = N'Pre-approval is not scheduled for today.';
        END
        -----------------------------------------------------------------------
        -- Step 10: Pre-approval must still be "Scheduled" (409 Conflict)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL AND ISNULL(@PreApprovalStatus, '') <> 'S'
        BEGIN
            -- 'S' = Scheduled. Any other status means the cab has already entered or exited.
            SET @HttpStatus = 409;
            SET @ErrorCode  = 'CAB_ALREADY_IN_OR_OUT';
            SET @Message    = N'Pre-approved cab has already entered or exited.';
        END
        -----------------------------------------------------------------------
        -- Step 11: Cab company must exist, be active and match the
        --          pre-approval (409 Conflict). Each check runs only while no
        --          earlier error exists (first failure wins).
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
           AND NOT EXISTS (SELECT 1
                           FROM   NIV_Cab_Company WITH (NOLOCK)
                           WHERE  cab_company_id = @cab_company_id
                             AND  status         = 'A')
        BEGIN
            SET @HttpStatus = 409;
            SET @ErrorCode  = 'INVALID_CAB_COMPANY';
            SET @ErrorField = 'cab_company_id';
            SET @Message    = N'Invalid cab company details.';
        END
        IF @HttpStatus IS NULL AND @cab_company_id <> @StoredCompanyId
        BEGIN
            SET @HttpStatus = 409;
            SET @ErrorCode  = 'CAB_COMPANY_MISMATCH';
            SET @ErrorField = 'cab_company_id';
            SET @Message    = N'The cab company provided does not match the pre-approved cab.';
        END
        -----------------------------------------------------------------------
        -- Step 12: Vehicle number must match the pre-approval (409 Conflict)
        -- Both numbers are reduced to the same canonical key (upper case,
        -- letters and digits only) so "MH 12-AB 1234" equals "mh12ab1234".
        -- The guard-entered key was already built in step 1.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SET @StoredVehicleKey = UPPER(ISNULL(@StoredVehicleNo, ''));
            SET @VehPos = PATINDEX('%[^A-Z0-9]%', @StoredVehicleKey COLLATE Latin1_General_BIN);
            WHILE @VehPos > 0
            BEGIN
                SET @StoredVehicleKey = STUFF(@StoredVehicleKey, @VehPos, 1, '');
                SET @VehPos = PATINDEX('%[^A-Z0-9]%', @StoredVehicleKey COLLATE Latin1_General_BIN);
            END
            IF @InputVehicleKey <> @StoredVehicleKey
            BEGIN
                SET @HttpStatus = 409;
                SET @ErrorCode  = 'CAB_VEHICLE_MISMATCH';
                SET @ErrorField = 'cab_vehicle_number';
                SET @Message    = N'The cab vehicle number provided does not match the pre-approved cab.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 13: Mark the cab as arrived (single atomic transaction)
        --   a. Pre-approval status  S -> INP
        --   b. Insert visitor record
        --   c. Insert visitor entry log
        --   d. Collect FCM tokens of the unit's residents
        -- Either everything succeeds or nothing is saved.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            BEGIN TRANSACTION;
            -- 13a. The "AND status = 'S'" predicate makes this race-safe: if two
            --      guards submit at the same time only one update succeeds.
            UPDATE Niv_Operations_Visitors_Pre_Approvals_Cab WITH (ROWLOCK)
            SET    updated_on = @Now,
                   status     = @ArrivedStatus
            WHERE  cab_preapproved_id = @PreApprovalId
              AND  status             = 'S';
            SET @RowsAffected = @@ROWCOUNT;
            IF @RowsAffected = 0
            BEGIN
                ROLLBACK TRANSACTION;
                SET @HttpStatus = 409;
                SET @ErrorCode  = 'CAB_ALREADY_IN_OR_OUT';
                SET @Message    = N'Pre-approved cab has already entered or exited.';
            END
            ELSE
            BEGIN
                -- 13b. Visitor record. photo_url = driver photo, id_proof_url = cab photo.
                --      The canonical vehicle key is stored for consistent searching.
                INSERT INTO Niv_Operations_Visitors WITH (ROWLOCK)
                       (soc_id, visitor_name, visitor_mobile_cont_code, visitor_mobile,
                        photo_url, id_proof_url, vehicle_number, cat_id, company_name,
                        status, arrived_at_gate)
                VALUES (@SocietyId, @VisitorName, 'N.A.', 'N.A.',
                        @cab_driver_pic, @cab_pic, @InputVehicleKey, @GuestCategoryId, 'CAB',
                        @ArrivedStatus, @GateId);
                SET @NewVisitorId = SCOPE_IDENTITY();
                -- 13c. Entry log for the visitor.
                INSERT INTO Niv_Operations_Visitor_Entry_Logs WITH (ROWLOCK)
                       (soc_id, visitor_id, pre_approval_id, unit_id, host_resident_id,
                        gate_id, entry_guard_id, exit_guard_id, entry_time, exit_time,
                        entry_photo_url, purpose, vehicle_number, status, denial_reason)
                VALUES (@SocietyId, @NewVisitorId, @PreApprovalId, @UnitId, @ResidentId,
                        @GateId, @StaffId, @StaffId, @CurrentTime, '00:00:00',
                        @cab_driver_pic, 'CAB_PICKUP_DROP', @InputVehicleKey, @ArrivedStatus, 'N.A.');
                SET @NewEntryLogId = SCOPE_IDENTITY();
                -- 13d. Collect the active FCM tokens of ALL active residents of the unit.
                --      Blank tokens are ignored (they cannot receive a notification).
                INSERT INTO @FcmTokens (user_id, token_id, fcm_token, device_platform, dinfo, ipadd)
                SELECT t.userid, t.tokenid, t.fcm_token, t.device_platform, t.dinfo, t.ipadd
                FROM   NIV_FCM_Device_Tokens AS t WITH (NOLOCK)
                WHERE  t.isactive = 'A'
                  AND  ISNULL(LTRIM(RTRIM(t.fcm_token)), '') <> ''
                  AND  t.userid IN (
                            SELECT r.user_id
                            FROM   Niv_Residents AS r WITH (NOLOCK)
                            WHERE  r.unit_id   = @UnitId
                              AND  r.is_active = 'A'
                       );
                IF NOT EXISTS (SELECT 1 FROM @FcmTokens)
                BEGIN
                    -- No resident of the unit can be notified: undo the whole arrival.
                    ROLLBACK TRANSACTION;
                    SET @HttpStatus = 409;
                    SET @ErrorCode  = 'FCM_TOKEN';
                    SET @Message    = N'Unable to process the request, Please try again.';
                END
                ELSE
                BEGIN
                    COMMIT TRANSACTION;
                    SET @FcmJson = (
                        SELECT fcm_token, device_platform, dinfo, ipadd
                        FROM   @FcmTokens
                        FOR JSON PATH
                    );
                    -- Success
                    SET @HttpStatus = 201;
                    SET @Message    = N'Cab arrival recorded successfully, Waiting for Resident Approval.';
                    SET @DataJson = (SELECT @NewVisitorId                          AS visitorId,
                                            @NewEntryLogId                         AS entryLogId,
                                            @PreApprovalId                         AS cabPreApprovedId,
                                            @GateId                                AS gateId,
                                            CONVERT(VARCHAR(8), @CurrentTime, 108) AS entryTime,
                                            @ArrivedStatus                         AS [status],
                                            JSON_QUERY(@FcmJson)                   AS fcmTokens
                                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
                END   -- FCM token check
            END       -- status update succeeded
        END           -- Step 13 (@HttpStatus IS NULL)
    END TRY
    BEGIN CATCH
        -- Capture error details first (before ROLLBACK).
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        -- Roll back anything left open, otherwise the log insert would be undone too.
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        -- Log the error. A failure here must never hide the original error.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@TraceId, @ProcName, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Intentionally empty: logging is best-effort.
        END CATCH
        -- Generic message for the caller; the real error is in Niv_Error_Log (by trace id).
        SET @DataJson   = NULL;
        SET @HttpStatus = 500;
        SET @ErrorCode  = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField = NULL;
        SET @Message    = N'An unexpected error occurred. Please contact support with the trace id.';
    END CATCH
    ---------------------------------------------------------------------------
    -- Build the standard JSON response (same shape for success and failure)
    ---------------------------------------------------------------------------
    IF @HttpStatus NOT BETWEEN 200 AND 299
    BEGIN
        SET @ErrorJson = (SELECT @ErrorCode  AS code,
                                 @ErrorField AS field,
                                 @Message    AS message
                          FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);   -- NULL field is omitted
    END
    SET @MetaJson = (SELECT @TraceId                        AS traceId,
                            @ProcName                       AS [procedure],
                            CONVERT(VARCHAR(23), @Now, 126) AS [timestamp]
                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
    SET @ResponseJson = (SELECT CAST(CASE WHEN @HttpStatus BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS success,
                                @HttpStatus            AS [status],
                                @Message               AS [message],
                                JSON_QUERY(@DataJson)  AS [data],
                                JSON_QUERY(@ErrorJson) AS [error],
                                JSON_QUERY(@MetaJson)  AS meta
                         FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES);
    SELECT @ResponseJson AS response_json;
END
GO
