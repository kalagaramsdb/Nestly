/****** Object:  StoredProcedure [dbo].[USP_Guard_Preapproved_Domestic_Help_Arrived_Atgate_Web]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
/* ============================================================================
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-11-21 - Venkata Ramana
-- Modified:    2026-11-21 - Venkata Ramana - Refactor (see Change log)
-- Modified:    2026-11-26 - Venkata Ramana - FCM tokens added, bug fixes (see Change log)
-- Description: (WEB variant - session type 'W') Records the arrival at the gate of a PRE-APPROVED domestic help
--              person. The guard scans/selects the pre-approval, captures the
--              person's photo and confirms the domestic help company.
--
--              Flow:
--                1. Normalise and validate input parameters        (400)
--                2. Validate IP address (IPv4 / IPv6)              (400)
--                3. Validate guard session token                   (401 / 403)
--                4. Resolve active guard profile                   (403)
--                5. Confirm guard is on duty and resolve the gate  (403)
--                6. Load the pre-approval                          (404)
--                7. Confirm the host resident is active            (404)
--                8. Pre-approval must be scheduled for today       (409)
--                9. Pre-approval must still be 'S' (Scheduled)     (409)
--               10. Domestic help company must exist and be active (422)
--               11. Company must match the pre-approved company    (409)
--               12. Collect active FCM tokens of the unit's active
--                   residents; at least one is required            (409)
--               13. In ONE transaction:
--                     a. Pre-approval status  S -> INP (In Premises)
--                     b. Insert visitor row
--                     c. Insert visitor entry-log row
--                   COMMIT -> 201 Created
--               Any unexpected error -> ROLLBACK, row written to
--               dbo.Niv_Error_Log, generic 500 returned (trace id only).
--
-- Parameters:
--   @guardtoken                    Encrypted guard WEB session token (type 'W')
--   @ipadd                         Client IP address (IPv4 or IPv6)
--   @dinfo                         Client device information (required)
--   @domestic_help_preapproved_id  Pre-approval being checked in
--   @domestic_person_pic           Photo of the person captured at the gate
--   @domestic_company_company_id   Domestic help company id selected by guard
--
-- Returns:     A single row, single column [response] holding JSON.
--
--   Success (HTTP 201):
--   {
--     "success": true,
--     "statusCode": 201,
--     "message": "Domestic help arrival recorded successfully.",
--     "data":  { "visitorId": 0, "entryLogId": 0, "preApprovalId": 0,
--                "gateId": 0, "status": "INP", "entryTime": "HH:mm:ss",
--                "fcmTokens": [ { "fcm_token": "...", "device_platform": "...",
--                                 "dinfo": "...", "ipadd": "..." } ] },
--     "error": null,
--     "meta":  { "traceId": "GUID", "procedure": "[dbo].[...]",
--                "timestamp": "yyyy-MM-ddTHH:mm:ss" }
--   }
--
--   Failure (HTTP 400/401/403/404/409/422/500):
--   {
--     "success": false,
--     "statusCode": 409,
--     "message": "...",
--     "data":  null,
--     "error": { "code": "MACHINE_READABLE_CODE", "field": "param or null" },
--     "meta":  { ...same as above... }
--   }
--
--   HTTP status codes used:
--     201 Created      - visitor + entry log created
--     400 Bad Request  - missing / malformed input
--     401 Unauthorized - session token invalid or expired
--     403 Forbidden    - guard inactive, not on duty, or session forbidden
--     404 Not Found    - pre-approval / resident not found
--     409 Conflict     - wrong date, wrong state, company mismatch, no FCM
--                        token for the unit, race lost
--     422 Unprocessable- well-formed but invalid company id
--     500 Server Error - unexpected exception (details only in Niv_Error_Log)
--
-- Change log:
--   2026-11-21  Venkata Ramana
--     - Replaced the template placeholder SELECT <@Param1, sysname, @p1>...
--       (invalid syntax - the procedure could not run) with a JSON response.
--     - Added SET XACT_ABORT ON and a TRY ... CATCH block.
--     - Added BEGIN TRANSACTION / COMMIT TRANSACTION around the three writes.
--       The original called ROLLBACK TRANSACTION with no open transaction
--       (error 3903) and the update + inserts were not atomic.
--     - Added Niv_Error_Log logging in the CATCH block (trace id, procedure,
--       error number, message, line, created_on).
--     - Response changed to a standard JSON envelope with correct plain HTTP
--       status codes (201 on success, was no response at all).
--     - Fixed copy-paste leftovers from the delivery procedure:
--         * ErrorField 'delivery_preapproved_id' -> 'domestic_help_preapproved_id'
--         * ErrorField 'domestic_Help_company_id' -> 'domestic_company_company_id'
--           (now matches the real parameter name)
--         * Error codes DELIVERY_* -> DOMESTIC_HELP_*
--         * Messages that said "delivery person" now say "domestic help"
--         * @VisitorName 'Delivery Person' -> 'Domestic Help'
--     - Removed NOLOCK hints: the reads drive authorisation and state
--       decisions, so dirty reads could let a stale row through.
--     - Race condition: the status 'S' -> 'INP' update is conditional on
--       status = 'S' and its @@ROWCOUNT is checked inside the transaction, so
--       two guards cannot check the same person in twice.
--     - Id checks changed from = 0 to <= 0 (negative ids are also invalid).
--     - Removed unused variables (@ExpectedTime, @ResponseJson duplicates).
--     - Corrected spelling in comments and messages; normalised keyword
--       casing, indentation and the step numbering.
--     - CREATE PROCEDURE -> CREATE OR ALTER PROCEDURE (SQL Server 2016 SP1+).
--
--   2026-11-26  Venkata Ramana
--     - Added FCM token collection: active FCM device tokens of all active
--       residents of the host unit are returned in data.fcmTokens so the
--       caller can push the arrival notification. Added @FcmTokens table
--       variable and @FcmJson.
--     - Business rule: arrival is rejected (409, FCM_TOKEN_NOT_FOUND) when no
--       resident of the unit has an active FCM token.
--     - BUG FIX: the block structure was missing one END (the success branch
--       closed two of the three open BEGINs), so the procedure did not
--       compile. Block structure repaired and re-indented.
--     - BUG FIX: @FcmJson was built but never added to the response. It is
--       now returned as data.fcmTokens (via JSON_QUERY, so it is embedded as
--       a JSON array and not an escaped string).
--     - BUG FIX: FCM tokens were collected INSIDE the transaction, after the
--       visitor and entry-log inserts, and everything was rolled back if none
--       were found. Rollback does not reset IDENTITY, so every rejected
--       request burned a visitor id and an entry-log id. The lookup is now
--       its own step (12) BEFORE the transaction, so nothing is written
--       when the request is rejected.
--     - BUG FIX: NOLOCK hints re-introduced on the FCM / resident reads were
--       removed (same reason as the 2026-11-21 change: the result drives a
--       decision). Objects are now schema-qualified (dbo.).
--     - BUG FIX: company comparison "<> @StoredCompanyId" evaluates to UNKNOWN
--       when the pre-approval has a NULL company, which let the request pass
--       the mismatch check. Now ISNULL(@StoredCompanyId, 0) is compared.
--     - Replaced the IN (subquery) with an INNER JOIN + DISTINCT so a token
--       is returned once even if the user maps to more than one resident row.
--     - Error code FCM_TOKEN -> FCM_TOKEN_NOT_FOUND (descriptive, consistent
--       with the other codes); message made specific.
--     - Normalisation: stray comment label "8d" renumbered to match the flow;
--       file header said ALTER PROCEDURE, now CREATE OR ALTER PROCEDURE as the
--       change log states; header flow, return sample and status-code notes
--       updated; step 13 comments renumbered (13a/13b/13c).
--
--     - Web variant: identical to the mobile procedure except that the session
--       is validated with type 'W' (mobile uses 'M'). The same fixes, FCM
--       step and change-log entries apply to both procedures; keep them in sync.
--
-- Review notes (behaviour kept as-is because the schema is not visible here):
--     - @dinfo is validated but not stored anywhere. Persist it if audit of
--       the device is required.
--     - exit_guard_id is set to the entry guard on the entry log row. It is
--       probably meant to be NULL/0 until exit; change only if the column is
--       nullable or a 0 sentinel is accepted.
--     - The pre-approval is not filtered by society id; the resident lookup
--       (which is scoped to @SocietyId) is what ties it to the guard's
--       society. Add soc_id to the pre-approval filter if the column exists.
--     - IPv4-mapped IPv6 (e.g. ::ffff:1.2.3.4) is rejected by the validator.
--     - Table name Niv_Duty_Roaster_Guard is an existing object name and is
--       intentionally left unchanged.
--     - @PassPhrase is hard-coded. Move it to a secured configuration source.
--     - Rejecting the arrival when no FCM token exists (step 12) is a business
--       decision: the person is blocked at the gate if no resident has the app
--       registered. Consider allowing the arrival and just skipping the push.
--     - The FCM response includes the device ip/dinfo of residents; confirm the
--       caller is allowed to see these, or drop them from the JSON.
-- =============================================
============================================================================ */
CREATE   PROCEDURE [dbo].[USP_Guard_Preapproved_Domestic_Help_Arrived_Atgate_Web]
    @guardtoken                    VARCHAR(MAX),
    @ipadd                         VARCHAR(100),
    @dinfo                         VARCHAR(100),
    @domestic_help_preapproved_id  BIGINT,
    @domestic_person_pic           VARBINARY(MAX),
    @domestic_company_company_id   BIGINT
AS
BEGIN
    SET NOCOUNT ON;     -- Suppress row-count messages so only the JSON result set is returned
    SET XACT_ABORT ON;  -- Any run-time error dooms the transaction and jumps to CATCH
    ---------------------------------------------------------------------------
    -- Constants
    ---------------------------------------------------------------------------
    DECLARE @PassPhrase      VARCHAR(100) = 'KTS';              -- Passphrase used to decrypt stored session tokens
    DECLARE @GuestCategoryId INT          = 64;                 -- Visitor category id for "GUEST"
    DECLARE @VisitorName     VARCHAR(100) = 'Domestic Help';    -- Placeholder: name is not captured at the gate
    ---------------------------------------------------------------------------
    -- Response / tracing
    ---------------------------------------------------------------------------
    DECLARE @TraceId      UNIQUEIDENTIFIER = NEWID();
    DECLARE @ProcName     NVARCHAR(400)    = QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    DECLARE @HttpStatus   INT              = NULL;  -- NULL = no outcome yet
    DECLARE @ErrorCode    VARCHAR(50)      = NULL;  -- Machine-readable error identifier
    DECLARE @ErrorField   VARCHAR(50)      = NULL;  -- Offending input, when applicable
    DECLARE @Message      NVARCHAR(500)    = NULL;  -- Human-readable message
    DECLARE @DataJson     NVARCHAR(MAX)    = NULL;  -- "data" node of the envelope
    DECLARE @ErrorJson    NVARCHAR(MAX)    = NULL;  -- "error" node of the envelope
    DECLARE @MetaJson     NVARCHAR(MAX)    = NULL;  -- "meta" node of the envelope
    DECLARE @ResponseJson NVARCHAR(MAX)    = NULL;  -- Final JSON returned to the caller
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
    DECLARE @PreApprovalId     BIGINT      = 0;
    DECLARE @ResidentId        BIGINT      = NULL;
    DECLARE @UnitId            BIGINT      = NULL;
    DECLARE @ResidentFound     BIT         = 0;
    DECLARE @ExpectedDate      DATE        = NULL;
    DECLARE @PreApprovalStatus VARCHAR(10) = NULL;
    DECLARE @StoredCompanyId   BIGINT      = 0;     -- Domestic help company on the pre-approval
    DECLARE @NewVisitorId      BIGINT      = NULL;
    DECLARE @NewEntryLogId     BIGINT      = NULL;
    DECLARE @RowsAffected      INT         = 0;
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
    -- Error capture (used by the CATCH block)
    ---------------------------------------------------------------------------
    DECLARE @ErrNumber    INT            = NULL;
    DECLARE @ErrMessage   NVARCHAR(4000) = NULL;
    DECLARE @ErrLine      INT            = NULL;
    DECLARE @LogFailed    BIT            = 0;       -- Set if writing to Niv_Error_Log itself failed
    BEGIN TRY
        -----------------------------------------------------------------------
        -- Step 1: Normalise and validate input parameters (400 Bad Request)
        -----------------------------------------------------------------------
        SET @guardtoken                   = LTRIM(RTRIM(ISNULL(@guardtoken, '')));
        SET @ipadd                        = LTRIM(RTRIM(ISNULL(@ipadd,      '')));
        SET @dinfo                        = LTRIM(RTRIM(ISNULL(@dinfo,      '')));
        SET @domestic_help_preapproved_id = ISNULL(@domestic_help_preapproved_id, 0);
        SET @domestic_company_company_id  = ISNULL(@domestic_company_company_id,  0);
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
        ELSE IF @domestic_help_preapproved_id <= 0
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'domestic_help_preapproved_id';
            SET @Message    = N'Domestic help pre-approval details are required.';
        END
        ELSE IF ISNULL(DATALENGTH(@domestic_person_pic), 0) = 0
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'domestic_person_pic';
            SET @Message    = N'Domestic help person picture is required.';
        END
        ELSE IF @domestic_company_company_id <= 0
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'domestic_company_company_id';
            SET @Message    = N'Domestic help company details are required.';
        END
        -----------------------------------------------------------------------
        -- Step 2: Validate the IP address - IPv4 or IPv6 (400 Bad Request)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SET @ColonCount = LEN(@ipadd) - LEN(REPLACE(@ipadd, ':', ''));
            -- The longest valid textual IPv6 address is 45 characters.
            IF LEN(@ipadd) <= 45
            BEGIN
                IF @ipadd LIKE '%.%' AND @ColonCount = 0
                BEGIN
                    -- IPv4: exactly 3 dots, digits and dots only, four octets of
                    -- 1-3 digits, each 0-255, no leading zeros. Empty octets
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
                SET @HttpStatus = 400;  -- Malformed input is a 400
                SET @ErrorCode  = 'INVALID_IP_ADDRESS';
                SET @ErrorField = 'ipadd';
                SET @Message    = N'Request declined. Invalid IP address.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 3: Validate the guard session token (401 / 403)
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
        -- Step 4: Resolve the guard profile (403 Forbidden)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT TOP (1)
                   @StaffId = sd.staff_id
            FROM   dbo.Niv_Staff_Details AS sd
            INNER JOIN dbo.Niv_Vendor    AS v
                    ON v.vendor_id = sd.vendor_id
            WHERE  sd.vendor_id      = @VendorId
              AND  sd.soc_id         = @SocietyId
              AND  sd.staff_type     = 'G'          -- G = Guard
              AND  sd.status         = 'A'          -- A = Active
              AND  v.contract_status = 'A'          -- A = Active contract
            ORDER BY sd.staff_id;
            IF @StaffId = 0
            BEGIN
                SET @HttpStatus = 403;
                SET @ErrorCode  = 'GUARD_PROFILE_INACTIVE';
                SET @Message    = N'Guard profile is not in an active state.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 5: Confirm the guard is on duty and resolve the gate (403)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT TOP (1)
                   @GateId = drg.gate_id
            FROM   dbo.Niv_Duty_Roaster_Guard AS drg
            WHERE  drg.soc_id   = @SocietyId
              AND  drg.staff_id = @StaffId
              AND  drg.status   = 'IN'              -- IN = currently on duty
            ORDER BY drg.gate_id;
            IF @GateId = 0
            BEGIN
                SET @HttpStatus = 403;
                SET @ErrorCode  = 'GUARD_NOT_IN_DUTY';
                SET @Message    = N'Guard is not on duty.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 6: Load the pre-approval (404 Not Found)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT @PreApprovalId     = pa.domestic_help_preapproved_id,
                   @ResidentId        = pa.resident_id,
                   @StoredCompanyId   = pa.domestic_help_company,
                   @ExpectedDate      = pa.expected_date,
                   @PreApprovalStatus = pa.status
            FROM   dbo.Niv_Operations_Visitors_Pre_Approvals_Domestic_Help AS pa
            WHERE  pa.domestic_help_preapproved_id = @domestic_help_preapproved_id;
            IF @PreApprovalId = 0
            BEGIN
                SET @HttpStatus = 404;
                SET @ErrorCode  = 'PRE_APPROVAL_NOT_FOUND';
                SET @ErrorField = 'domestic_help_preapproved_id';
                SET @Message    = N'Pre-approval not found.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 7: Confirm the host resident is active in this society (404)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT @UnitId        = r.unit_id,
                   @ResidentFound = 1
            FROM   dbo.Niv_Residents AS r
            WHERE  r.residents_id = @ResidentId
              AND  r.soc_id       = @SocietyId
              AND  r.is_active    = 'A';            -- A = Active
            IF @ResidentFound = 0
            BEGIN
                SET @HttpStatus = 404;
                SET @ErrorCode  = 'RESIDENT_NOT_FOUND';
                SET @Message    = N'Resident not found.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 8: Pre-approval must be scheduled for today (409 Conflict)
        -- ISNULL guards against a NULL expected date slipping through.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
           AND ISNULL(@ExpectedDate, '19000101') <> @Today
        BEGIN
            SET @HttpStatus = 409;
            SET @ErrorCode  = 'PRE_APPROVAL_NOT_SCHEDULED_FOR_TODAY';
            SET @Message    = N'Pre-approval is not scheduled for today.';
        END
        -----------------------------------------------------------------------
        -- Step 9: Pre-approval must still be "Scheduled" (409 Conflict)
        -- 'S' = Scheduled. Any other status means the domestic help person has
        -- already entered or exited (or the pre-approval is no longer valid).
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
           AND ISNULL(@PreApprovalStatus, '') <> 'S'
        BEGIN
            SET @HttpStatus = 409;
            SET @ErrorCode  = 'DOMESTIC_HELP_ALREADY_IN_OR_OUT';
            SET @Message    = N'Pre-approved domestic help person has already entered or exited.';
        END
        -----------------------------------------------------------------------
        -- Step 10: Domestic help company must exist and be active (422)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
           AND NOT EXISTS (
                   SELECT 1
                   FROM   dbo.NIV_Domestic_Help_Company AS dc
                   WHERE  dc.Domestic_Help_Company_ID = @domestic_company_company_id
                     AND  dc.status                   = 'A'     -- A = Active
               )
        BEGIN
            SET @HttpStatus = 422;
            SET @ErrorCode  = 'INVALID_DOMESTIC_HELP_COMPANY';
            SET @ErrorField = 'domestic_company_company_id';
            SET @Message    = N'Invalid domestic help company details.';
        END
        -----------------------------------------------------------------------
        -- Step 11: Company must match the one on the pre-approval (409)
        -- ISNULL: a NULL stored company must count as a mismatch (a plain
        -- "<> NULL" comparison is UNKNOWN and would let the request through).
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
           AND @domestic_company_company_id <> ISNULL(@StoredCompanyId, 0)
        BEGIN
            SET @HttpStatus = 409;
            SET @ErrorCode  = 'DOMESTIC_HELP_COMPANY_MISMATCH';
            SET @ErrorField = 'domestic_company_company_id';
            SET @Message    = N'The domestic help company provided does not match the pre-approved details.';
        END
        -----------------------------------------------------------------------
        -- Step 12: Collect the active FCM tokens of ALL active residents of
        -- the unit (409 Conflict if none). Done BEFORE the transaction so a
        -- rejected request writes nothing and burns no IDENTITY values.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            INSERT INTO @FcmTokens (user_id, token_id, fcm_token, device_platform, dinfo, ipadd)
            SELECT DISTINCT
                   t.userid, t.tokenid, t.fcm_token, t.device_platform, t.dinfo, t.ipadd
            FROM   dbo.NIV_FCM_Device_Tokens AS t
            INNER JOIN dbo.Niv_Residents     AS r
                    ON r.user_id = t.userid
            WHERE  t.isactive  = 'A'                -- A = Active token
              AND  r.unit_id   = @UnitId
              AND  r.is_active = 'A';               -- A = Active resident
            IF NOT EXISTS (SELECT 1 FROM @FcmTokens)
            BEGIN
                SET @HttpStatus = 409;
                SET @ErrorCode  = 'FCM_TOKEN_NOT_FOUND';
                SET @Message    = N'Unable to notify the resident. No active device found for this unit.';
            END
            ELSE
            BEGIN
                SET @FcmJson = (
                    SELECT fcm_token, device_platform, dinfo, ipadd
                    FROM   @FcmTokens
                    FOR JSON PATH
                );
            END
        END
        -----------------------------------------------------------------------
        -- Step 13: Record the arrival (single atomic transaction)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            BEGIN TRANSACTION;
            -- 13a. Move the pre-approval from Scheduled to In Premises.
            --      The "status = 'S'" predicate makes this a compare-and-set:
            --      if another guard got there first, zero rows are updated.
            UPDATE dbo.Niv_Operations_Visitors_Pre_Approvals_Domestic_Help WITH (ROWLOCK)
            SET    updated_on = @Now,
                   status     = 'INP'               -- INP = In Premises
            WHERE  domestic_help_preapproved_id = @domestic_help_preapproved_id
              AND  status                       = 'S';
            SET @RowsAffected = @@ROWCOUNT;
            IF @RowsAffected = 0
            BEGIN
                ROLLBACK TRANSACTION;
                SET @HttpStatus = 409;
                SET @ErrorCode  = 'DOMESTIC_HELP_ALREADY_IN_OR_OUT';
                SET @Message    = N'Pre-approved domestic help person has already entered or exited.';
            END
            ELSE
            BEGIN
                -- 13b. Visitor row.
                INSERT INTO dbo.Niv_Operations_Visitors WITH (ROWLOCK)
                       (soc_id, visitor_name, visitor_mobile_cont_code, visitor_mobile,
                        photo_url, id_proof_url, vehicle_number, cat_id, company_name,
                        status, arrived_at_gate)
                VALUES (@SocietyId, @VisitorName, 'N.A.', 'N.A.',
                        @domestic_person_pic, CONVERT(VARBINARY(MAX), 'N.A.'), 'N.A.', @GuestCategoryId, 'DOMESTIC_HELP',
                        'INP', @GateId);
                SET @NewVisitorId = SCOPE_IDENTITY();
                -- 13c. Entry log for the visitor.
                INSERT INTO dbo.Niv_Operations_Visitor_Entry_Logs WITH (ROWLOCK)
                       (soc_id, visitor_id, pre_approval_id, unit_id, host_resident_id,
                        gate_id, entry_guard_id, exit_guard_id, entry_time, exit_time,
                        entry_photo_url, purpose, vehicle_number, status, denial_reason)
                VALUES (@SocietyId, @NewVisitorId, @PreApprovalId, @UnitId, @ResidentId,
                        @GateId, @StaffId, @StaffId, @CurrentTime, '00:00:00',
                        @domestic_person_pic, 'DOMESTIC_HELP', 'N.A.', 'INP', 'N.A.');
                SET @NewEntryLogId = SCOPE_IDENTITY();
                COMMIT TRANSACTION;
                -- Success payload (built after COMMIT; FCM JSON was prepared in step 12)
                SET @HttpStatus = 201;  -- Created
                SET @Message    = N'Domestic help arrival recorded successfully.';
                SET @DataJson   = (
                    SELECT @NewVisitorId                          AS visitorId,
                           @NewEntryLogId                         AS entryLogId,
                           @PreApprovalId                         AS preApprovalId,
                           @GateId                                AS gateId,
                           'INP'                                  AS [status],
                           CONVERT(VARCHAR(8), @CurrentTime, 108) AS entryTime,
                           JSON_QUERY(@FcmJson)                   AS fcmTokens
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                );
            END
        END
    END TRY
    BEGIN CATCH
        -----------------------------------------------------------------------
        -- Unexpected error: capture, roll back, log, and return a generic 500.
        -- Internal details are never returned to the client; the caller gets
        -- only the trace id, which maps to the Niv_Error_Log row.
        -----------------------------------------------------------------------
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        -- Roll back first: with XACT_ABORT ON the transaction may be doomed
        -- (XACT_STATE = -1) and no write, including the log insert, can succeed
        -- until it is rolled back.
        IF @@TRANCOUNT > 0
        BEGIN
            ROLLBACK TRANSACTION;
        END
        -- Log the error. A failure here must never mask the original error.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@TraceId, @ProcName, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            SET @LogFailed = 1;
        END CATCH
        SET @HttpStatus = 500;
        SET @ErrorCode  = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField = NULL;
        SET @Message    = N'An unexpected error occurred. Please contact support with the trace id.';
        SET @DataJson   = NULL;
    END CATCH
    ---------------------------------------------------------------------------
    -- Build the JSON response (runs for success, handled errors and exceptions)
    ---------------------------------------------------------------------------
    IF @HttpStatus >= 400
    BEGIN
        SET @ErrorJson = (
            SELECT @ErrorCode  AS code,
                   @ErrorField AS field
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    SET @MetaJson = (
        SELECT CAST(@TraceId AS VARCHAR(36))      AS traceId,
               @ProcName                          AS [procedure],
               CONVERT(VARCHAR(19), @Now, 126)    AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    SET @ResponseJson = (
        SELECT CAST(CASE WHEN @HttpStatus BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS success,
               @HttpStatus                 AS statusCode,
               @Message                    AS [message],
               JSON_QUERY(@DataJson)       AS [data],
               JSON_QUERY(@ErrorJson)      AS error,
               JSON_QUERY(@MetaJson)       AS meta
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS response;
END
GO
