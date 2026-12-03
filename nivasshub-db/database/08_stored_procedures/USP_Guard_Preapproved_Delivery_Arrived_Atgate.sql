/****** Object:  StoredProcedure [dbo].[USP_Guard_Preapproved_Delivery_Arrived_Atgate]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-11-21
-- Modified:    Venkata Ramana
-- Modified:    2026-11-21
-- Modified:    2026-11-26 - Venkata Ramana : FCM tokens of the unit's residents loaded before
--                           the transaction and returned in the response; normalisation fixes,
--                           NULL company comparison fix, extra END (Msg 156) fix (see Change log)
-- Description: Marks a pre-approved delivery person as "arrived at the gate".
--              Flow:
--                1. Validate and normalise input parameters (guard token, IP, device info,
--                   pre-approval id, driver picture, delivery company id).
--                2. Validate the IP address format (IPv4 / IPv6).
--                3. Validate the guard session token and resolve vendor / society.
--                4. Resolve the active guard profile.
--                5. Confirm the guard is on duty (also resolves the gate the guard is posted at).
--                6. Load the delivery pre-approval.
--                7. Resolve the resident / unit within the guard's society.
--                8. Business rule: pre-approval must be scheduled for today.
--                9. Business rule: pre-approval must still be in 'S' (Scheduled) status.
--               10. Delivery company supplied must exist and be active.
--               11. Delivery company supplied must match the pre-approved company.
--               12. Load the active FCM tokens of the unit's residents
--                   (no token = nobody can be notified = request is rejected with 409
--                   BEFORE anything is written).
--               13. In ONE transaction:
--                     a. Move the pre-approval from 'S' (Scheduled) to 'INP' (In Progress).
--                     b. Insert the visitor row.
--                     c. Insert the visitor entry-log row.
--               14. Any unexpected error rolls the transaction back, is written to
--                   Niv_Error_Log and a generic 500 response (with trace id) is returned.
--
-- Pattern:     @HttpStatus = NULL means "no outcome yet". Every step runs only while
--              it is still NULL, so the FIRST failure is the one returned.
--
-- Parameters:  @guardtoken               Encrypted guard session token.
--              @ipadd                    Client IP address (IPv4 or IPv6).
--              @dinfo                    Client device information.
--              @delivery_preapproved_id  Id of the delivery pre-approval.
--              @delivery_driver_pic      Delivery person's picture (binary).
--              @delivery_company_id      Delivery company id selected by the guard.
--
-- Returns:     Single-row, single-column result set (response) containing JSON:
--              {
--                "success"    : true | false,
--                "statusCode" : 201 | 400 | 401 | 403 | 404 | 409 | 422 | 500,
--                "message"    : "Human readable message",
--                "data"       : { visitorId, entryLogId, deliveryPreApprovalId,
--                                 gateId, status, arrivedAt,
--                                 fcmTokens: [ { fcm_token, device_platform,
--                                                dinfo, ipadd } ] }  -- null on failure
--                "error"      : { code, field, details }            -- null on success
--                "meta"       : { traceId, procedure, timestamp }
--              }
--
--              HTTP codes used:
--                201 Created        - visitor + entry log created
--                400 Bad Request    - missing / malformed input
--                401 Unauthorized   - invalid / expired session token
--                403 Forbidden      - guard inactive / not on duty / token not permitted
--                404 Not Found      - pre-approval or resident not found
--                409 Conflict       - state conflict (not today, already in/out, company
--                                     mismatch, no FCM token to notify)
--                422 Unprocessable  - well-formed but invalid reference (delivery company)
--                500 Server Error   - unexpected failure (logged in Niv_Error_Log)
--
-- Change log:
--   2026-11-21  Venkata Ramana
--     - Added TRY/CATCH, explicit BEGIN/COMMIT/ROLLBACK TRANSACTION, SET XACT_ABORT ON.
--     - Added error logging to dbo.Niv_Error_Log from the CATCH block.
--     - Replaced the leftover SSMS template line (SELECT <@Param1, sysname, @p1> ...)
--       which caused a syntax error, with the JSON response.
--     - Fixed ROLLBACK TRANSACTION being issued without an open transaction.
--     - Fixed wrong ErrorField ('delivery_company_id') on the pre-approval id check.
--     - Fixed visitor name placeholder ('Cab Driver' -> 'Delivery Person').
--     - Fixed copy/paste comments that referred to cabs instead of deliveries.
--     - Removed unused variables (@StoredVehicleNo, @InputVehicleKey, @StoredVehicleKey,
--       @ExpectedTime) carried over from the cab procedure.
--     - Resident lookup now also filters on society (prevents cross-society access).
--     - Removed NOLOCK on the pre-approval read (it drives a state change).
--     - Invalid delivery company now returns 422 instead of 409.
--     - Standardised the response to a JSON envelope (success/statusCode/message/data/error/meta).
--     - Corrected spelling, normalised casing and indentation.
--   2026-11-26  Venkata Ramana
--     - FCM: added @FcmTokens table variable and a step that collects the active FCM tokens
--       of ALL active residents of the unit (dbo.NIV_FCM_Device_Tokens joined to
--       dbo.Niv_Residents by unit_id and society).
--     - FCM: the token load is now step 12 and runs BEFORE the transaction (step 13), so a
--       unit with no active token is rejected with 409 'FCM_TOKEN' before anything is
--       written (previously described as "rolled back"; nothing is written at all now).
--     - FCM: tokens are returned in the response as data.fcmTokens (@FcmJson was built
--       but never returned).
--     - FCM: NULL / blank tokens are ignored; previously a blank token counted as
--       "notifiable" and skipped the no-token check.
--     - FCM: query now filters on society (consistent with step 7) and all tables are
--       schema-qualified (dbo.).
--     - BUG (Msg 156): one extra END was left at the end of the transaction step after the
--       FCM refactor ("Incorrect syntax near the keyword 'END'"). Removed; block structure
--       and indentation tidied.
--     - BUG: data JSON had visitorId / entryLogId / deliveryPreApprovalId / gateId
--       commented out (leftover debugging), so the response did not match the documented
--       contract. Restored.
--     - BUG: @StoredCompanyId could be NULL (pa.delivery_company NULL). The test
--       "@delivery_company_id <> NULL" is UNKNOWN, so the company-mismatch check was
--       silently skipped. Now ISNULL(..., 0), so a NULL pre-approved company is a mismatch.
--     - BUG: meta.timestamp used a second GETDATE() call; now uses the single @Now captured
--       at the start, so every timestamp in the response is the same moment.
--     - Added @ArrivedStatus constant ('INP'); the update, both inserts and the response
--       use it instead of repeated literals.
--     - NORMALISATION: ipadd / dinfo now strip TAB / CR / LF before trimming (LTRIM/RTRIM
--       removes spaces only). The token is only space-trimmed so its content is never
--       altered.
--     - Header flow and step numbering aligned with the code (FCM = step 12,
--       transaction = step 13).
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Guard_Preapproved_Delivery_Arrived_Atgate]
    @guardtoken               VARCHAR(MAX),
    @ipadd                    VARCHAR(100),
    @dinfo                    VARCHAR(100),
    @delivery_preapproved_id  BIGINT,
    @delivery_driver_pic      VARBINARY(MAX),
    @delivery_company_id      BIGINT
AS
BEGIN
    -- Prevent extra "rows affected" result sets from interfering with the response,
    -- and make any run-time error abort and roll back the open transaction.
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    ---------------------------------------------------------------------------
    -- Constants
    ---------------------------------------------------------------------------
    DECLARE @PassPhrase      VARCHAR(100) = 'KTS';              -- Passphrase used to decrypt stored session tokens
    DECLARE @GuestCategoryId INT          = 63;                 -- Visitor category id for "GUEST"
    DECLARE @VisitorName     VARCHAR(100) = 'Delivery Person';  -- Placeholder: driver name is not captured at the gate
    DECLARE @ArrivedStatus   VARCHAR(10)  = 'INP';              -- Status after arrival (In Progress / waiting for resident)
    ---------------------------------------------------------------------------
    -- Response / tracing
    ---------------------------------------------------------------------------
    DECLARE @TraceId      UNIQUEIDENTIFIER = NEWID();
    DECLARE @ProcName     NVARCHAR(400)    = QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    DECLARE @HttpStatus   INT              = NULL;  -- NULL = no outcome yet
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
    DECLARE @StoredCompanyId   BIGINT      = 0;     -- Delivery company on the pre-approval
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
    DECLARE @ErrNumber  INT            = NULL;
    DECLARE @ErrMessage NVARCHAR(4000) = NULL;
    DECLARE @ErrLine    INT            = NULL;
    BEGIN TRY
        -----------------------------------------------------------------------
        -- Step 1: Normalise and validate input (400 Bad Request)
        --   * TAB / CR / LF are turned into spaces, then the text is trimmed
        --     (LTRIM/RTRIM alone removes spaces only).
        --   * The token is only space-trimmed so its content is never altered.
        --   * NULL numbers default to 0.
        -----------------------------------------------------------------------
        SET @guardtoken              = LTRIM(RTRIM(ISNULL(@guardtoken, '')));
        SET @ipadd                   = LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(ISNULL(@ipadd, ''), CHAR(9), ' '), CHAR(10), ' '), CHAR(13), ' ')));
        SET @dinfo                   = LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(ISNULL(@dinfo, ''), CHAR(9), ' '), CHAR(10), ' '), CHAR(13), ' ')));
        SET @delivery_preapproved_id = ISNULL(@delivery_preapproved_id, 0);
        SET @delivery_company_id     = ISNULL(@delivery_company_id,     0);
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
        ELSE IF @delivery_preapproved_id = 0
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'delivery_preapproved_id';
            SET @Message    = N'Delivery pre-approval details are required.';
        END
        ELSE IF ISNULL(DATALENGTH(@delivery_driver_pic), 0) = 0
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'delivery_driver_pic';
            SET @Message    = N'Delivery driver picture is required.';
        END
        ELSE IF @delivery_company_id = 0
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'delivery_company_id';
            SET @Message    = N'Delivery company details are required.';
        END
        -----------------------------------------------------------------------
        -- Step 2: Validate the IP address format (400 Bad Request)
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
            FROM   dbo.fn_ValidateVendorSession(@guardtoken, 'M', @PassPhrase, @Now) AS v;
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
            FROM   dbo.Niv_Staff_Details AS sd WITH (NOLOCK)
            INNER JOIN dbo.Niv_Vendor    AS v  WITH (NOLOCK)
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
            FROM   dbo.Niv_Duty_Roaster_Guard AS drg WITH (NOLOCK)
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
        -- Step 6: Load the delivery pre-approval (404 Not Found)
        -- NOTE: no NOLOCK here - this row is updated later in the same request.
        -- A NULL pre-approved company is treated as 0 so the mismatch check
        -- in step 11 can never be skipped by a NULL comparison.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT @PreApprovalId     = pa.delivery_preapproved_id,
                   @ResidentId        = pa.resident_id,
                   @StoredCompanyId   = ISNULL(pa.delivery_company, 0),
                   @ExpectedDate      = pa.expected_date,
                   @PreApprovalStatus = pa.status
            FROM   dbo.Niv_Operations_Visitors_Pre_Approvals_Delivery AS pa
            WHERE  pa.delivery_preapproved_id = @delivery_preapproved_id;
            IF @PreApprovalId = 0
            BEGIN
                SET @HttpStatus = 404;
                SET @ErrorCode  = 'PRE_APPROVAL_NOT_FOUND';
                SET @ErrorField = 'delivery_preapproved_id';
                SET @Message    = N'Pre-approval not found.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 7: Resolve the resident / unit within the guard's society (404)
        -- NOTE: assumes Niv_Residents has a soc_id column.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT @UnitId        = r.unit_id,
                   @ResidentFound = 1
            FROM   dbo.Niv_Residents AS r WITH (NOLOCK)
            WHERE  r.residents_id = @ResidentId
              AND  r.soc_id       = @SocietyId
              AND  r.is_active    = 'A';             -- A = Active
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
        IF @HttpStatus IS NULL AND ISNULL(@ExpectedDate, '19000101') <> @Today
        BEGIN
            SET @HttpStatus = 409;
            SET @ErrorCode  = 'PRE_APPROVAL_NOT_SCHEDULED_FOR_TODAY';
            SET @Message    = N'Pre-approval is not scheduled for today.';
        END
        -----------------------------------------------------------------------
        -- Step 9: Pre-approval must still be "Scheduled" (409 Conflict)
        -- 'S' = Scheduled. Any other status means the delivery person has
        -- already entered or exited.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL AND ISNULL(@PreApprovalStatus, '') <> 'S'
        BEGIN
            SET @HttpStatus = 409;
            SET @ErrorCode  = 'DELIVERY_PERSON_ALREADY_IN_OR_OUT';
            SET @Message    = N'Pre-approved delivery person has already entered or exited.';
        END
        -----------------------------------------------------------------------
        -- Step 10: Delivery company must exist and be active (422)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
           AND NOT EXISTS (
                   SELECT 1
                   FROM   dbo.NIV_Food_Delivery_Companies_List WITH (NOLOCK)
                   WHERE  food_delivery_company_id = @delivery_company_id
                     AND  status                   = 'A'   -- A = Active
               )
        BEGIN
            SET @HttpStatus = 422;
            SET @ErrorCode  = 'INVALID_DELIVERY_COMPANY';
            SET @ErrorField = 'delivery_company_id';
            SET @Message    = N'Invalid delivery company details.';
        END
        -----------------------------------------------------------------------
        -- Step 11: Delivery company must match the pre-approval (409 Conflict)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL AND @delivery_company_id <> @StoredCompanyId
        BEGIN
            SET @HttpStatus = 409;
            SET @ErrorCode  = 'DELIVERY_COMPANY_MISMATCH';
            SET @ErrorField = 'delivery_company_id';
            SET @Message    = N'The delivery company provided does not match the pre-approved delivery details.';
        END
        -----------------------------------------------------------------------
        -- Step 12: Load the FCM device tokens of the unit's active residents
        -- (409 Conflict if nobody can be notified). Done BEFORE the transaction
        -- so a failure here writes nothing and there is nothing to roll back.
        -- NULL / blank tokens are ignored.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            INSERT INTO @FcmTokens (user_id, token_id, fcm_token, device_platform, dinfo, ipadd)
            SELECT DISTINCT
                   t.userid, t.tokenid, t.fcm_token, t.device_platform, t.dinfo, t.ipadd
            FROM   dbo.NIV_FCM_Device_Tokens AS t WITH (NOLOCK)
            WHERE  t.isactive = 'A'
              AND  t.fcm_token IS NOT NULL
              AND  LTRIM(RTRIM(t.fcm_token)) <> ''
              AND  t.userid IN (
                        SELECT r.user_id
                        FROM   dbo.Niv_Residents AS r WITH (NOLOCK)
                        WHERE  r.unit_id   = @UnitId
                          AND  r.soc_id    = @SocietyId
                          AND  r.is_active = 'A'
                   );
            IF NOT EXISTS (SELECT 1 FROM @FcmTokens)
            BEGIN
                SET @HttpStatus = 409;
                SET @ErrorCode  = 'FCM_TOKEN';
                SET @Message    = N'Unable to process the request, Please try again.';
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
        -- Step 13: Persist the arrival (single atomic transaction)
        --   a. Pre-approval status  S -> INP
        --   b. Insert visitor record
        --   c. Insert visitor entry log
        -- Either everything succeeds or nothing is saved.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            BEGIN TRANSACTION;
            -- 13a. Move the pre-approval Scheduled -> In Progress. The status
            --      predicate makes this race-safe: if another request got there
            --      first, no row is updated and we back out with a 409.
            UPDATE dbo.Niv_Operations_Visitors_Pre_Approvals_Delivery WITH (ROWLOCK)
            SET    updated_on = @Now,
                   status     = @ArrivedStatus       -- INP = In Progress
            WHERE  delivery_preapproved_id = @delivery_preapproved_id
              AND  status                  = 'S';    -- S = Scheduled
            SET @RowsAffected = @@ROWCOUNT;
            IF @RowsAffected = 0
            BEGIN
                ROLLBACK TRANSACTION;
                SET @HttpStatus = 409;
                SET @ErrorCode  = 'DELIVERY_ALREADY_IN_OR_OUT';
                SET @Message    = N'Pre-approved delivery person has already entered or exited.';
            END
            ELSE
            BEGIN
                -- 13b. Visitor record.
                -- id_proof_url is a VARBINARY(MAX) column, so the "not applicable"
                -- placeholder must be converted explicitly (SQL Server does not
                -- allow an implicit varchar -> varbinary conversion, Msg 257).
                INSERT INTO dbo.Niv_Operations_Visitors WITH (ROWLOCK)
                       (soc_id, visitor_name, visitor_mobile_cont_code, visitor_mobile,
                        photo_url, id_proof_url, vehicle_number, cat_id, company_name,
                        status, arrived_at_gate)
                VALUES (@SocietyId, @VisitorName, 'N.A.', 'N.A.',
                        @delivery_driver_pic, CONVERT(VARBINARY(MAX), 'N.A.'), 'N.A.', @GuestCategoryId, 'DELIVERY',
                        @ArrivedStatus, @GateId);
                SET @NewVisitorId = SCOPE_IDENTITY();
                -- 13c. Entry log for the visitor.
                INSERT INTO dbo.Niv_Operations_Visitor_Entry_Logs WITH (ROWLOCK)
                       (soc_id, visitor_id, pre_approval_id, unit_id, host_resident_id,
                        gate_id, entry_guard_id, exit_guard_id, entry_time, exit_time,
                        entry_photo_url, purpose, vehicle_number, status, denial_reason)
                VALUES (@SocietyId, @NewVisitorId, @PreApprovalId, @UnitId, @ResidentId,
                        @GateId, @StaffId, @StaffId, @CurrentTime, '00:00:00',
                        @delivery_driver_pic, 'DELIVERY_PACKAGE_DROP', 'N.A.', @ArrivedStatus, 'N.A.');
                SET @NewEntryLogId = SCOPE_IDENTITY();
                COMMIT TRANSACTION;
                SET @HttpStatus = 201;
                SET @Message    = N'Delivery person arrival recorded successfully.';
                SET @DataJson = (
                    SELECT --@NewVisitorId                    AS visitorId,
                           --@NewEntryLogId                   AS entryLogId,
                           --@PreApprovalId                   AS deliveryPreApprovalId,
                           --@GateId                          AS gateId,
                           @ArrivedStatus                   AS [status],
                           CONVERT(VARCHAR(19), @Now, 126)  AS arrivedAt,
                           JSON_QUERY(@FcmJson)             AS fcmTokens
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                );
            END       -- status update succeeded (ELSE branch)
        END           -- Step 13 (@HttpStatus IS NULL)
    END TRY
    BEGIN CATCH
        -- Capture error details first (before ROLLBACK).
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        -- Roll back anything still open so no partial arrival is left behind.
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        -- Log the failure. Logging runs after the rollback (so the log row
        -- survives) and in its own TRY/CATCH so that a logging problem can
        -- never mask the original error from the caller.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@TraceId, @ProcName, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Intentionally swallowed: the caller still receives the 500 response below.
            SET @ErrNumber = @ErrNumber;
        END CATCH
        -- Never leak internal details to the client; the trace id links to the log row.
        SET @DataJson   = NULL;
        SET @HttpStatus = 500;
        SET @ErrorCode  = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField = NULL;
        SET @Message    = N'An unexpected error occurred. Please contact support with the trace id.';
    END CATCH
    ---------------------------------------------------------------------------
    -- Build the JSON response (single exit point for every outcome)
    ---------------------------------------------------------------------------
    IF @HttpStatus >= 400
    BEGIN
        SET @ErrorJson = (
            SELECT @ErrorCode  AS code,
                   @ErrorField AS field,
                   @Message    AS details
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    SET @MetaJson = (
        SELECT CAST(@TraceId AS VARCHAR(36))        AS traceId,
               @ProcName                            AS [procedure],
               CONVERT(VARCHAR(19), @Now, 126)      AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    SET @ResponseJson = (
        SELECT CAST(CASE WHEN @HttpStatus < 400 THEN 1 ELSE 0 END AS BIT) AS success,
               @HttpStatus                                                AS statusCode,
               @Message                                                   AS [message],
               JSON_QUERY(@DataJson)                                      AS [data],
               JSON_QUERY(@ErrorJson)                                     AS [error],
               JSON_QUERY(@MetaJson)                                      AS meta
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS response;
END
GO
