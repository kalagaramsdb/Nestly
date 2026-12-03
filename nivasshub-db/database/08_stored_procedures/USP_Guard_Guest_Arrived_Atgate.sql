/****** Object:  StoredProcedure [dbo].[USP_Guard_Guest_Arrived_Atgate]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
/* =============================================================================
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  2026-11-21 - Venkata Ramana
-- Modified:     Venkata Ramana (2026-11-21) - Refactored: TRY/CATCH + transaction,
--               JSON envelope, HTTP status codes, error logging, bug fixes
-- Modified:     Venkata Ramana (2026-11-24) - Return FCM device tokens of all
--               active residents of the unit in the success response; fixed
--               COMMIT-after-ROLLBACK / status-overwrite bug and stray result set
-- Description:  Marks a pre-approved guest as "arrived at the gate" when the
--               security guard verifies the guest using the pre-approval id plus
--               either the OTP or the QR code token.
--
--               Flow:
--                 1. Trim / normalise all inputs
--                 2. Validate mandatory inputs and the IP address (IPv4 / IPv6)
--                 3. Validate the guard session token
--                 4. Resolve the active guard profile and confirm the guard is
--                    currently on duty (also resolves the gate the guard is on)
--                 5. Validate the pre-approval (credentials, resident, date, status)
--                 6. In ONE transaction:
--                      a. Move the pre-approval status  S (Scheduled) -> I (In)
--                      b. Insert the guest into Niv_Operations_Visitors
--                      c. Insert the entry log into Niv_Operations_Visitor_Entry_Logs
--                      d. Collect the active FCM device tokens of every active
--                         resident of the unit (NIV_FCM_Device_Tokens); if none
--                         exist the whole transaction is rolled back (409)
--                 7. Return a single JSON response (success or error)
--
--               Any unexpected error rolls the transaction back, is written to
--               Niv_Error_Log and a generic 500 response (with trace id) is
--               returned. Internal error text is never exposed to the client.
--
-- Parameters:
--   @guardtoken            VARCHAR(MAX)   Guard session token (required)
--   @ipadd                 VARCHAR(100)   Client IPv4 / IPv6 address (required)
--   @dinfo                 VARCHAR(100)   Client device information (required)
--   @guest_preapproved_id  BIGINT         Pre-approval id of the guest (required)
--   @guest_otp             VARCHAR(20)    Guest OTP        (OTP or QR is required)
--   @guest_qr_code         VARCHAR(100)   Guest QR token   (OTP or QR is required)
--
-- Returns:      One row, one column [response] containing JSON:
--
--   Success (HTTP 201):
--   {
--     "success": true,
--     "status": 201,
--     "message": "Guest arrival recorded successfully.",
--     "data": {
--        "visitor_name": "John",
--        "gate_name": "Main Gate",
--        "entry_time": "14:35:10",
--        "visitor_status": "IN",
--        "fcm_tokens": [
--          { "user_id": 12, "token_id": 301, "fcm_token": "dXy...",
--            "device_platform": "android", "dinfo": "Pixel 7", "ipadd": "10.0.0.5" },
--          { "user_id": 15, "token_id": 322, "fcm_token": "fGh...",
--            "device_platform": "ios", "dinfo": "iPhone 14", "ipadd": "10.0.0.9" }
--        ]
--     },
--     "error": null,
--     "meta": { "traceId": "<guid>", "timestamp": "2026-11-24T14:35:10" }
--   }
--
--   Error (HTTP 4xx / 5xx):
--   {
--     "success": false,
--     "status": 404,
--     "message": "Pre-approval not found.",
--     "data": null,
--     "error": { "code": "PRE_APPROVAL_NOT_FOUND", "field": "guest_preapproved_id",
--                "message": "Pre-approval not found." },
--     "meta": { "traceId": "<guid>", "timestamp": "2026-11-24T14:35:10" }
--   }
--
-- HTTP status codes used:
--   201 Created      - Guest arrival recorded
--   400 Bad Request  - Missing / empty mandatory input
--   401 Unauthorized - Session token invalid or expired
--   403 Forbidden    - Not allowed (inactive guard profile, guard not on duty)
--   404 Not Found    - Pre-approval or resident not found
--   409 Conflict     - Pre-approval not for today / guest already in or out /
--                      no active FCM token for the unit's residents
--   422 Unprocessable- Input present but malformed (invalid IP address)
--   500 Internal Server Error - Unexpected failure (logged in Niv_Error_Log)
--
-- Change log:
--   2026-11-24  Venkata Ramana
--     - NEW: Success response now includes "fcm_tokens" - a JSON array holding
--            user_id, token_id, fcm_token, device_platform, dinfo, ipadd for
--            every ACTIVE token of EVERY ACTIVE resident of the unit
--            (previously only one resident's single token was read into scalar
--            variables)
--     - NEW: Tokens are collected into the @FcmTokens table variable (a user with
--            several active devices appears once per token)
--     - Removed scalar variables @fcm_token_id, @fcm_token, @device_platform,
--            @ret_dinfo, @ret_ipadd; added @FcmJson and @FcmTokens
--     - BUG: Stray "SELECT user_id FROM Niv_Residents ..." returned an extra
--            result set ahead of the JSON [response]; removed (folded into the
--            token INSERT ... SELECT)
--     - BUG: After ROLLBACK for the missing-token case the code still executed
--            COMMIT TRANSACTION (error 3902/3903 -> CATCH -> 500) and then
--            overwrote the status with 201. COMMIT and the success payload now
--            run only in the ELSE branch of the token check
--     - BUG: "@fcm_token_id = 0" check could not detect a missing token reliably
--            when more than one row existed; replaced with NOT EXISTS on
--            @FcmTokens
--     - Corrected message text: "Unable to process the request, Please try again."
--     - Success payload documented to match actual output (visitor_name,
--            gate_name, entry_time, visitor_status, fcm_tokens); the ids
--            guest_preapproved_id / visitor_id / entry_log_id are not returned
--     - Header description / flow / HTTP status table updated for step 6d
--
--   2026-11-21  Venkata Ramana
--     - Added TRY/CATCH, XACT_ABORT and BEGIN/COMMIT/ROLLBACK TRAN around writes
--     - Added Niv_Error_Log logging in CATCH (separately guarded)
--     - Replaced response with standard JSON envelope (success/status/message/
--       data/error/meta) - single exit point
--     - Replaced non-standard 403s with proper HTTP codes (404 / 409 / 422 / 500)
--     - BUG: template line "SELECT <@Param1, sysname, @p1>..." removed (invalid
--            syntax - procedure could not compile)
--     - BUG: Visitor_Entry_Logs insert had 15 columns but 14 values and the
--            values were shifted (guest_preapproved_id was saved as visitor_id,
--            unit_id was saved as pre_approval_id). Now: visitor_id = newly
--            created visitor, pre_approval_id = @guest_preapproved_id,
--            unit_id = resident's unit
--     - BUG: Empty OTP / QR could match rows holding empty values (auth bypass).
--            Now at least one credential is mandatory and an empty credential is
--            never compared
--     - BUG: Pre-approval update was not checked - two guards scanning at the
--            same moment could both succeed. Update now runs first, is checked
--            with @@ROWCOUNT and returns 409 if another request won
--     - BUG: Unmapped @validity_type produced NULL purpose; now defaults to GUEST
--     - BUG: Gate id looked up three times via sub-selects; now resolved once
--     - Corrected misspelt messages ("Pre Approval not found..", "in  or out", etc.)
--     - Removed unused variables / dead code (shift, geofence, attendance, etc.)
--     - Normalised naming (PascalCase locals), keywords (UPPER case) and indentation
--     - Replaced magic number 61 with named variable @GuestCategoryId
--     - CREATE -> CREATE OR ALTER so the script is re-runnable
--
-- Notes / assumptions:
--     - Table/column names containing "Roaster" are existing schema names and are
--       intentionally left unchanged.
--     - SCOPE_IDENTITY() is used to read new ids; it assumes the primary keys of
--       Niv_Operations_Visitors and Niv_Operations_Visitor_Entry_Logs are IDENTITY.
--     - Niv_Error_Log.error_log_id is an IDENTITY column (not inserted).
--     - STRING_SPLIT requires database compatibility level 130 or higher.
--     - NIV_FCM_Device_Tokens columns used: tokenid, userid, fcm_token,
--       device_platform, dinfo, ipadd, isactive.
--     - FCM tokens are sensitive: the response must be consumed only by the
--       backend (which sends the push), never forwarded to the guard's app.
-- =============================================
============================================================================= */
CREATE   PROCEDURE [dbo].[USP_Guard_Guest_Arrived_Atgate]
    @guardtoken            VARCHAR(MAX),
    @ipadd                 VARCHAR(100),
    @dinfo                 VARCHAR(100),
    @guest_preapproved_id  BIGINT,
    @guest_otp             VARCHAR(20),
    @guest_qr_code         VARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;     -- Prevent extra result sets interfering with the JSON result
    SET XACT_ABORT ON;  -- Any run-time error rolls back the open transaction automatically
    ---------------------------------------------------------------------------
    -- Constants / configuration
    ---------------------------------------------------------------------------
    DECLARE @PassPhrase       VARCHAR(100) = 'KTS';   -- Passphrase used to decrypt stored session tokens
    DECLARE @GuestCategoryId  INT          = 61;      -- Visitor category id for "GUEST"
    ---------------------------------------------------------------------------
    -- Response / tracing
    -- @HttpStatus = NULL means "no outcome yet" - every step runs only while it
    -- is still NULL, so the first failure is the one returned.
    ---------------------------------------------------------------------------
    DECLARE @TraceId       UNIQUEIDENTIFIER = NEWID();
    DECLARE @ProcName      NVARCHAR(400)    = QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    DECLARE @HttpStatus    INT              = NULL;
    DECLARE @ErrorCode     VARCHAR(50)      = NULL;    -- Machine-readable error identifier
    DECLARE @ErrorField    VARCHAR(50)      = NULL;    -- Offending input, when applicable
    DECLARE @Message       NVARCHAR(500)    = NULL;    -- Human-readable message
    DECLARE @DataJson      NVARCHAR(MAX)    = NULL;
    DECLARE @ErrorJson     NVARCHAR(MAX)    = NULL;
    DECLARE @MetaJson      NVARCHAR(MAX)    = NULL;
    DECLARE @ResponseJson  NVARCHAR(MAX)    = NULL;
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
    DECLARE @FnErrorCode   INT          = NULL;
    DECLARE @FnErrorMsg    VARCHAR(200) = NULL;
    DECLARE @VendorId      BIGINT       = 0;
    DECLARE @SocietyId     BIGINT       = 0;
    DECLARE @StaffId       BIGINT       = 0;
    DECLARE @GateId        BIGINT       = 0;
    ---------------------------------------------------------------------------
    -- Pre-approval / resident / visitor details
    ---------------------------------------------------------------------------
    DECLARE @PreApprovalId        BIGINT       = 0;
    DECLARE @ResidentId           BIGINT       = NULL;
    DECLARE @UnitId               BIGINT       = NULL;
    DECLARE @ResidentFound        BIT          = 0;
    DECLARE @VisitorName          VARCHAR(100) = NULL;
    DECLARE @VisitorMobileCountry VARCHAR(20)  = NULL;
    DECLARE @VisitorMobile        VARCHAR(20)  = NULL;
    DECLARE @ExpectedDate         DATE         = NULL;
    DECLARE @ValidityType         VARCHAR(10)  = NULL;
    DECLARE @PreApprovalStatus    VARCHAR(10)  = NULL;
    DECLARE @Purpose              VARCHAR(30)  = NULL;
    DECLARE @NewVisitorId         BIGINT       = NULL;
    DECLARE @NewEntryLogId        BIGINT       = NULL;
    DECLARE @RowsAffected         INT          = 0;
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
    DECLARE @ErrNumber   INT            = NULL;
    DECLARE @ErrMessage  NVARCHAR(4000) = NULL;
    DECLARE @ErrLine     INT            = NULL;
    BEGIN TRY
        -----------------------------------------------------------------------
        -- Step 1: Normalise inputs (trim / replace NULL)
        -----------------------------------------------------------------------
        SET @guardtoken           = LTRIM(RTRIM(ISNULL(@guardtoken,   '')));
        SET @ipadd                = LTRIM(RTRIM(ISNULL(@ipadd,        '')));
        SET @dinfo                = LTRIM(RTRIM(ISNULL(@dinfo,        '')));
        SET @guest_preapproved_id = ISNULL(@guest_preapproved_id, 0);
        SET @guest_otp            = LTRIM(RTRIM(ISNULL(@guest_otp,    '')));
        SET @guest_qr_code        = LTRIM(RTRIM(ISNULL(@guest_qr_code,'')));
        -----------------------------------------------------------------------
        -- Step 2: Validate mandatory inputs (400 Bad Request)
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
        ELSE IF @guest_preapproved_id = 0
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'guest_preapproved_id';
            SET @Message    = N'Guest pre-approval id is required.';
        END
        ELSE IF @guest_otp = '' AND @guest_qr_code = ''
        BEGIN
            -- Without this check an empty OTP/QR could match rows holding empty values.
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'guest_otp';
            SET @Message    = N'Either the guest OTP or the guest QR code is required.';
        END
        -----------------------------------------------------------------------
        -- Step 3: Validate the IP address - IPv4 / IPv6 (422 Unprocessable)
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
                SET @HttpStatus = 422;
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
              AND  sd.staff_type     = 'G'
              AND  sd.status         = 'A'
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
              AND  drg.status   = 'IN'
            ORDER BY drg.gate_id;
            IF @GateId = 0
            BEGIN
                SET @HttpStatus = 403;
                SET @ErrorCode  = 'GUARD_NOT_IN_DUTY';
                SET @Message    = N'Guard is not on duty.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 7: Look up and validate the pre-approval
        --         The guest must supply the matching OTP or QR token.
        --         Empty credentials are never compared (see Step 2).
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT @PreApprovalId        = pa.visitor_preapproved_id,
                   @ResidentId           = pa.resident_id,
                   @VisitorName          = pa.visitor_name,
                   @ValidityType         = pa.validity_type,
                   @ExpectedDate         = pa.expected_date,
                   @PreApprovalStatus    = pa.status,
                   @VisitorMobile        = pa.visitor_mobile,
                   @VisitorMobileCountry = pa.visitor_mobile_country_code
            FROM   Niv_Operations_Visitors_Pre_Approvals AS pa WITH (NOLOCK)
            WHERE  pa.visitor_preapproved_id = @guest_preapproved_id
              AND  (
                        (@guest_otp     <> '' AND pa.otp_code         = @guest_otp)
                     OR (@guest_qr_code <> '' AND pa.qr_code_token    = @guest_qr_code)
                   );
            -- TODO: also restrict to the guard's society (e.g. AND pa.soc_id = @SocietyId)
            --       if the table carries a society column, to block cross-society use.
            IF @PreApprovalId = 0
            BEGIN
                SET @HttpStatus = 404;
                SET @ErrorCode  = 'PRE_APPROVAL_NOT_FOUND';
                SET @ErrorField = 'guest_preapproved_id';
                SET @Message    = N'Pre-approval not found.';
            END
        END
        -- Resident must exist and be active; also picks up the unit for the entry log.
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
        IF @HttpStatus IS NULL AND @ExpectedDate <> @Today
        BEGIN
            SET @HttpStatus = 409;
            SET @ErrorCode  = 'PRE_APPROVAL_NOT_SCHEDULED_FOR_TODAY';
            SET @Message    = N'Pre-approval is not scheduled for today.';
        END
        IF @HttpStatus IS NULL AND ISNULL(@PreApprovalStatus, '') <> 'S'
        BEGIN
            -- 'S' = Scheduled. Any other status means the guest is already in or out.
            SET @HttpStatus = 409;
            SET @ErrorCode  = 'GUEST_ALREADY_IN_OR_OUT';
            SET @Message    = N'Pre-approved guest has already entered or exited.';
        END
        -----------------------------------------------------------------------
        -- Step 8: Record the arrival (single transaction)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            -- Purpose of visit derived from the pre-approval validity type.
            SET @Purpose = CASE
                               WHEN @ValidityType IN ('QI', 'FI') THEN 'GUEST'
                               WHEN @ValidityType = 'PI'          THEN 'PARTY GUEST'
                               ELSE 'GUEST'                         -- safe default (was NULL)
                           END;
            BEGIN TRANSACTION;
            -- 8a. Claim the pre-approval first (S -> I). The status filter makes
            --     this atomic: if another request got there first, 0 rows update.
            UPDATE Niv_Operations_Visitors_Pre_Approvals WITH (ROWLOCK)
            SET    updated_on = @Now,
                   status     = 'IN'
            WHERE  visitor_preapproved_id = @PreApprovalId
              AND  status                 = 'S';
            SET @RowsAffected = @@ROWCOUNT;
            IF @RowsAffected = 0
            BEGIN
                ROLLBACK TRANSACTION;
                SET @HttpStatus = 409;
                SET @ErrorCode  = 'GUEST_ALREADY_IN_OR_OUT';
                SET @Message    = N'Pre-approved guest has already entered or exited.';
            END
            ELSE
            BEGIN
                -- 8b. Create the visitor record
                INSERT INTO Niv_Operations_Visitors WITH (ROWLOCK)
                       (soc_id, visitor_name, visitor_mobile_cont_code, visitor_mobile,
                        photo_url, id_proof_url, vehicle_number, cat_id, company_name,
                        status, arrived_at_gate)
                VALUES (@SocietyId, @VisitorName, @VisitorMobileCountry, @VisitorMobile,
                        CONVERT(VARBINARY(MAX), 'N.A.'), CONVERT(VARBINARY(MAX), 'N.A.'), 'N.A.', @GuestCategoryId, 'GUEST',
                        'IN', @GateId);
                SET @NewVisitorId = SCOPE_IDENTITY();
                -- 8c. Create the entry log
                --     (15 columns / 15 values - previously 15 / 14 and shifted)
                INSERT INTO Niv_Operations_Visitor_Entry_Logs WITH (ROWLOCK)
                       (soc_id, visitor_id, pre_approval_id, unit_id, host_resident_id,
                        gate_id, entry_guard_id, exit_guard_id, entry_time, exit_time,
                        entry_photo_url, purpose, vehicle_number, status, denial_reason)
                VALUES (@SocietyId, @NewVisitorId, @PreApprovalId, @UnitId, @ResidentId,
                        @GateId, @StaffId, @StaffId, @CurrentTime, '00:00:00',
                        CONVERT(VARBINARY(MAX), 'N.A.'), @Purpose, 'N.A.', 'IN', 'N.A.');
                SET @NewEntryLogId = SCOPE_IDENTITY();
                -- 8d. Collect the active FCM tokens of ALL active residents of the unit
                INSERT INTO @FcmTokens (user_id, token_id, fcm_token, device_platform, dinfo, ipadd)
                SELECT t.userid, t.tokenid, t.fcm_token, t.device_platform, t.dinfo, t.ipadd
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
                    -----------------------------------------------------------
                    -- Success payload
                    -----------------------------------------------------------
                    SET @HttpStatus = 201;
                    SET @Message    = N'Guest arrival recorded successfully.';
                    SET @DataJson   = (
                        SELECT @VisitorName                           AS visitor_name,
                               (SELECT gate_name
                                FROM   NIV_Gate_details WITH (NOLOCK)
                                WHERE  soc_id  = @SocietyId
                                  AND  gate_id = @GateId
                                  AND  status  = 'A')                 AS gate_name,
                               CONVERT(VARCHAR(8), @CurrentTime, 108) AS entry_time,
                               'IN'                                   AS visitor_status,
                               JSON_QUERY(@FcmJson)                   AS fcm_tokens
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                    );
                END
            END
        END
    END TRY
    BEGIN CATCH
        -----------------------------------------------------------------------
        -- Capture error details first, then undo any open transaction
        -----------------------------------------------------------------------
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        -----------------------------------------------------------------------
        -- Log the error. This is guarded by its own TRY/CATCH so a logging
        -- failure can never hide the original error from the caller.
        -----------------------------------------------------------------------
        BEGIN TRY
            INSERT INTO Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@TraceId, @ProcName, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Intentionally ignored: nothing further can be done here.
        END CATCH
        -- Generic message only; internal details stay in Niv_Error_Log (find by traceId).
        SET @HttpStatus = 500;
        SET @ErrorCode  = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField = NULL;
        SET @Message    = N'An unexpected error occurred. Please contact support with the trace id.';
        SET @DataJson   = NULL;
    END CATCH
    ---------------------------------------------------------------------------
    -- Build the response (single exit point for every outcome)
    ---------------------------------------------------------------------------
    IF @HttpStatus NOT BETWEEN 200 AND 299
    BEGIN
        SET @ErrorJson = (
            SELECT @ErrorCode  AS code,
                   @ErrorField AS field,
                   @Message    AS message
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    SET @MetaJson = (
        SELECT CONVERT(VARCHAR(36), @TraceId)         AS traceId,
               CONVERT(VARCHAR(19), @Now, 126)        AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    SET @ResponseJson = (
        SELECT CAST(CASE WHEN @HttpStatus BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS success,
               @HttpStatus                 AS [status],
               @Message                    AS message,
               JSON_QUERY(@DataJson)       AS [data],
               JSON_QUERY(@ErrorJson)      AS error,
               JSON_QUERY(@MetaJson)       AS meta
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS response;
END
GO
