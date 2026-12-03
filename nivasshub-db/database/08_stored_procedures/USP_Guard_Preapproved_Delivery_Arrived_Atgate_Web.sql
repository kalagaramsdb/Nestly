/****** Object:  StoredProcedure [dbo].[USP_Guard_Preapproved_Delivery_Arrived_Atgate_Web]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-11-21
-- Modified:    Venkata Ramana
-- Modified:    2026-11-26
-- Description: Marks a pre-approved delivery person as "arrived at the gate".
--              Flow:
--                1. Validate and trim input parameters (guard token, IP, device info,
--                   pre-approval id, driver picture, delivery company id).
--                2. Validate the IP address format (IPv4 / IPv6).
--                3. Validate the guard session token and resolve vendor / society.
--                4. Resolve the active guard profile and confirm the guard is on duty
--                   (also resolves the gate the guard is posted at).
--                5. Load the delivery pre-approval and its resident / unit.
--                6. Load the resident's active FCM device tokens (for push notification).
--                7. Business rules: pre-approval must be scheduled for today, must
--                   still be in 'S' (Scheduled) status, and the delivery company
--                   supplied must be active and match the pre-approved company.
--                8. In ONE transaction:
--                     a. Move the pre-approval from 'S' (Scheduled) to 'INP' (In Progress).
--                     b. Insert the visitor row.
--                     c. Insert the visitor entry-log row.
--                9. Any unexpected error rolls the transaction back, is written to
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
--                                 gateId, residentId, status, arrivedAt,
--                                 fcmTokens: [ { fcmToken, deviceType } ] }  -- null on failure
--                "error"      : { code, field, details }        -- null on success
--                "meta"       : { traceId, procedure, timestamp }
--              }
--
--              HTTP codes used:
--                201 Created        - visitor + entry log created
--                400 Bad Request    - missing / malformed input
--                401 Unauthorized   - invalid / expired session token
--                403 Forbidden      - guard inactive / not on duty / token not permitted
--                404 Not Found      - pre-approval or resident not found
--                409 Conflict       - state conflict (not today, already in/out, company mismatch)
--                422 Unprocessable  - well-formed but invalid reference (delivery company)
--                500 Server Error   - unexpected failure (logged in Niv_Error_Log)
--
-- Change log:
--   2026-11-21  Venkata Ramana
--     - Added TRY/CATCH, explicit BEGIN/COMMIT/ROLLBACK TRANSACTION, SET XACT_ABORT ON.
--     - Added error logging to dbo.Niv_Error_Log from the CATCH block.
--     - Replaced the leftover SSMS template line with the JSON response.
--     - Fixed ROLLBACK TRANSACTION being issued without an open transaction.
--     - Fixed wrong ErrorField on the pre-approval id check.
--     - Fixed visitor name placeholder ('Cab Driver' -> 'Delivery Person').
--     - Fixed copy/paste comments that referred to cabs instead of deliveries.
--     - Removed unused variables carried over from the cab procedure.
--     - Resident lookup now also filters on society (prevents cross-society access).
--     - Removed NOLOCK on the pre-approval read (it drives a state change).
--     - Invalid delivery company now returns 422 instead of 409.
--     - Standardised the response to a JSON envelope.
--   2026-11-26  Venkata Ramana
--     - Added Step 7: load the resident's active FCM tokens.
--     - Response "data" now returns visitorId, entryLogId, deliveryPreApprovalId,
--       gateId, residentId and fcmTokens (previously commented out / missing).
--     - !! Niv_User_Device_Tokens and its columns are PLACEHOLDERS - replace them
--       with the real device-token table / columns before deploying.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Guard_Preapproved_Delivery_Arrived_Atgate_Web]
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
    -- Push notification (FCM) details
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
    DECLARE @FcmTokensJson     NVARCHAR(MAX) = NULL; -- Resident's active FCM tokens (JSON array)
    ---------------------------------------------------------------------------
    -- Error capture (used by the CATCH block)
    ---------------------------------------------------------------------------
    DECLARE @ErrNumber  INT            = NULL;
    DECLARE @ErrMessage NVARCHAR(4000) = NULL;
    DECLARE @ErrLine    INT            = NULL;
    BEGIN TRY
        -----------------------------------------------------------------------
        -- Step 1: Sanitise and validate input (400 Bad Request)
        -----------------------------------------------------------------------
        SET @guardtoken              = LTRIM(RTRIM(ISNULL(@guardtoken, '')));
        SET @ipadd                   = LTRIM(RTRIM(ISNULL(@ipadd,      '')));
        SET @dinfo                   = LTRIM(RTRIM(ISNULL(@dinfo,      '')));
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
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT @PreApprovalId     = pa.delivery_preapproved_id,
                   @ResidentId        = pa.resident_id,
                   @StoredCompanyId   = pa.delivery_company,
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
        -- NOTE: assumes Niv_Residents has a soc_id column (see hand-over notes).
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
        -------------------------------------------------------------------------
        ---- Step 7b: Load the resident's active FCM tokens (for push notification)
        ---- !! PLACEHOLDERS: replace Niv_User_Device_Tokens and its columns with
        ---- !! your real device-token table. If tokens are keyed by a user/login
        ---- !! id (not residents_id), join through the resident's user id.
        ---- To notify every member of the unit, filter on @UnitId instead.
        -------------------------------------------------------------------------
        --IF @HttpStatus IS NULL
        --BEGIN
        --    SET @FcmTokensJson = (
        --        SELECT t.fcm_token   AS fcmToken,
        --               t.device_type AS deviceType          -- optional: e.g. 'A' = Android, 'I' = iOS
        --        FROM   dbo.NIV_FCM_Device_Tokens AS t WITH (NOLOCK)   -- <-- your table
        --        WHERE  t.user_id   = @ResidentId                       -- <-- your key column
        --          AND  t.soc_id    = @SocietyId
        --          AND  t.is_active = 'A'
        --          AND  ISNULL(t.fcm_token, '') <> ''
        --        FOR JSON PATH
        --    );
        --END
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
        -- Step 13: Load the FCM device tokens of the unit's active residents
        -- (409 Conflict if nobody can be notified). Done BEFORE the transaction
        -- so a failure here does not write and then roll back three records.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            INSERT INTO @FcmTokens (user_id, token_id, fcm_token, device_platform, dinfo, ipadd)
            SELECT DISTINCT
                   t.userid, t.tokenid, t.fcm_token, t.device_platform, t.dinfo, t.ipadd
            FROM   NIV_FCM_Device_Tokens AS t WITH (NOLOCK)
            WHERE  t.isactive = 'A'
              AND  t.userid IN (
                        SELECT r.user_id
                        FROM   Niv_Residents AS r WITH (NOLOCK)
                        WHERE  r.unit_id   = @UnitId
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
        -- Step 12: Persist the arrival (single atomic transaction)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            BEGIN TRANSACTION;
            -- 12a. Move the pre-approval Scheduled -> In Progress. The status
            --      predicate makes this race-safe: if another request got there
            --      first, no row is updated and we back out with a 409.
            UPDATE dbo.Niv_Operations_Visitors_Pre_Approvals_Delivery WITH (ROWLOCK)
            SET    updated_on = @Now,
                   status     = 'INP'                -- INP = In Progress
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
                -- 12b. Visitor record.
                -- id_proof_url is a VARBINARY(MAX) column, so the "not applicable"
                -- placeholder must be converted explicitly (SQL Server does not
                -- allow an implicit varchar -> varbinary conversion, Msg 257).
                INSERT INTO dbo.Niv_Operations_Visitors WITH (ROWLOCK)
                       (soc_id, visitor_name, visitor_mobile_cont_code, visitor_mobile,
                        photo_url, id_proof_url, vehicle_number, cat_id, company_name,
                        status, arrived_at_gate)
                VALUES (@SocietyId, @VisitorName, 'N.A.', 'N.A.',
                        @delivery_driver_pic, CONVERT(VARBINARY(MAX), 'N.A.'), 'N.A.', @GuestCategoryId, 'DELIVERY',
                        'INP', @GateId);
                SET @NewVisitorId = SCOPE_IDENTITY();
                -- 12c. Entry log for the visitor.
                INSERT INTO dbo.Niv_Operations_Visitor_Entry_Logs WITH (ROWLOCK)
                       (soc_id, visitor_id, pre_approval_id, unit_id, host_resident_id,
                        gate_id, entry_guard_id, exit_guard_id, entry_time, exit_time,
                        entry_photo_url, purpose, vehicle_number, status, denial_reason)
                VALUES (@SocietyId, @NewVisitorId, @PreApprovalId, @UnitId, @ResidentId,
                        @GateId, @StaffId, @StaffId, @CurrentTime, '00:00:00',
                        @delivery_driver_pic, 'DELIVERY_PACKAGE_DROP', 'N.A.', 'INP', 'N.A.');
                SET @NewEntryLogId = SCOPE_IDENTITY();
                -- 12d. Collect the active FCM tokens of ALL active residents of the unit.
                --      Blank tokens are ignored (they cannot receive a notification).
                --INSERT INTO @FcmTokens (user_id, token_id, fcm_token, device_platform, dinfo, ipadd)
                --SELECT t.userid, t.tokenid, t.fcm_token, t.device_platform, t.dinfo, t.ipadd
                --FROM   dbo.NIV_FCM_Device_Tokens AS t WITH (NOLOCK)
                --WHERE  t.isactive = 'A'
                --  AND  ISNULL(LTRIM(RTRIM(t.fcm_token)), '') <> ''
                --  AND  t.userid IN (
                --            SELECT r.user_id
                --            FROM   dbo.Niv_Residents AS r WITH (NOLOCK)
                --            WHERE  r.unit_id   = @UnitId
                --              AND  r.soc_id    = @SocietyId
                --              AND  r.is_active = 'A'
                --       );
                --IF NOT EXISTS (SELECT 1 FROM @FcmTokens)
                --BEGIN
                --    -- No resident of the unit can be notified: undo the whole arrival.
                --    ROLLBACK TRANSACTION;
                --    SET @HttpStatus = 409;
                --    SET @ErrorCode  = 'FCM_TOKEN';
                --    SET @Message    = N'Unable to process the request, Please try again.';
                --END
                --ELSE
                --BEGIN
                    COMMIT TRANSACTION;
                    --SET @FcmJson = (
                    --    SELECT fcm_token, device_platform, dinfo, ipadd
                    --    FROM   @FcmTokens
                    --    FOR JSON PATH
                    --);
                SET @HttpStatus = 201;
                SET @Message    = N'Delivery person arrival recorded successfully.';
                SET @DataJson = (
                                    SELECT --@NewVisitorId                       AS visitorId,
                                           --@NewEntryLogId                      AS entryLogId,
                                           --@delivery_preapproved_id            AS deliveryPreApprovalId,
                                           --@GateId                             AS gateId,
                                           --@ResidentId                         AS residentId,
                                           'INP'                               AS [status],
                                           CONVERT(VARCHAR(19), @Now, 126)     AS arrivedAt,
                                           JSON_QUERY(ISNULL(@FcmJson, N'[]')) AS fcmTokens
                                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                                );
            END
        END
    END TRY
    BEGIN CATCH
        -- Roll back anything still open so no partial arrival is left behind.
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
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
        SELECT CAST(@TraceId AS VARCHAR(36))   AS traceId,
               @ProcName                       AS [procedure],
               CONVERT(VARCHAR(19), GETDATE(), 126) AS [timestamp]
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
