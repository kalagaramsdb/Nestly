/****** Object:  StoredProcedure [dbo].[USP_Guard_Clockin_Web]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 09-Nov-2026
-- Modified:    Venkata Ramana - 09-Nov-2026
-- Modified:
-- Description: Records a guard's web check-in for today's assigned duty.
--              Flow:
--                1. Trim / normalise inputs
--                2. Required-field validation                  (400)
--                3. IP address format validation (IPv4 / IPv6) (422)
--                4. Check-in location parsing and validation   (422)
--                5. Session (token) validation                 (401 / 403)
--                6. Guard profile resolution                   (403)
--                7. Today's duty roster + shift eligibility    (404 / 409 / 422)
--                8. Geofence check against the assigned gate   (403 / 422)
--                9. Record check-in (single transaction)       (409)
--               10. Build the JSON response                    (201)
--              Any unexpected error is rolled back, written to dbo.Niv_Error_Log
--              (with a trace id) and returned as a generic 500 response.
--
-- Parameters:
--   @guardtoken      VARCHAR(MAX)   Encrypted web session token of the guard.
--   @ipadd           VARCHAR(100)   Client IP address (IPv4 or IPv6 text form).
--   @dinfo           VARCHAR(100)   Client device information.
--   @checkinlocation NVARCHAR(MAX)  Guard location. Either JSON {"lat":..,"long":..}
--                                   (key "lng" is also accepted) or "lat,long".
--
-- Returns:     One result set, one row, two columns:
--                http_status  INT            HTTP status code the API layer should send.
--                response     NVARCHAR(MAX)  JSON body (envelope below).
--
--              Envelope (success - 201):
--              {
--                "success": true,
--                "status": 201,
--                "message": "Check-in recorded successfully.",
--                "data": { "dutyDate": "2026-11-09", "checkInTime": "09:58:12",
--                          "checkInMethod": "MOBILE", "dutyStatus": "IN",
--                          "distanceMeters": 12.4 },
--                "error": null,
--                "meta": { "traceId": "<guid>", "timestamp": "2026-11-09T04:28:12.123Z" }
--              }
--
--              Envelope (failure - 4xx / 500):
--              {
--                "success": false,
--                "status": 409,
--                "message": "You have already checked in to this shift.",
--                "data": null,
--                "error": { "code": "ALREADY_CHECKED_IN", "field": null },
--                "meta": { "traceId": "<guid>", "timestamp": "..." }
--              }
--
-- HTTP status / error code map:
--   201  (none)                          Check-in recorded
--   400  VALIDATION_ERROR                Required input missing
--   401  UNAUTHORIZED                    Session invalid / expired
--   403  FORBIDDEN                       Session valid but not permitted
--   403  GUARD_PROFILE_INACTIVE          Guard or vendor contract not active
--   403  OUTSIDE_DUTY_LOCATION           Guard is farther than @MaxDistanceMeters from the gate
--   404  DUTY_NOT_FOUND                  No duty assigned for today
--   409  ALREADY_CHECKED_IN              Duty already in progress / duplicate request
--   409  SHIFT_COMPLETED                 Shift already completed
--   409  DUTY_NOT_CHECK_IN_ELIGIBLE      Duty status does not allow check-in
--   422  INVALID_IP_ADDRESS              IP address is malformed
--   422  INVALID_LOCATION                Check-in location is malformed / out of range
--   422  INVALID_SHIFT                   Shift missing or inactive
--   422  CHECK_IN_TOO_EARLY              Before the allowed check-in window
--   422  GATE_LOCATION_NOT_CONFIGURED    Gate has no usable coordinates
--   500  INTERNAL_ERROR                  Unexpected failure (details in dbo.Niv_Error_Log by traceId)
--
-- Change log:
--   Date         By               Description
--   -----------  ---------------  ------------------------------------------------------
--   09-Nov-2026  Venkata Ramana   Initial version.
--   09-Nov-2026  Venkata Ramana   * Added TRY...CATCH, SET XACT_ABORT ON, and explicit
--                                   BEGIN/COMMIT/ROLLBACK TRANSACTION around the write.
--                                 * CATCH block now logs to dbo.Niv_Error_Log
--                                   (trace_id, procedure_name, error_number,
--                                   error_message, error_line, created_on).
--                                 * Response is now a standard JSON envelope
--                                   (success / status / message / data / error / meta).
--                                   Original never built or returned @ResponseJson.
--                                 * BUG: removed leftover template line
--                                   "SELECT <@Param1, sysname, @p1>, ..." (syntax error).
--                                 * BUG: step numbering was inconsistent (1 and 4 missing,
--                                   "6b"); renumbered and re-commented.
--                                 * BUG: duty lookup picked the lowest roster id of the day
--                                   even if it was COMPLETED while another shift was still
--                                   ASSIGNED; now prefers ASSIGNED, then IN, then earliest shift.
--                                 * BUG: attendance insert used a second GETDATE() call;
--                                   now uses the single captured @Today / @CheckInTimeText
--                                   so date and time can never straddle midnight.
--                                 * BUG: removed WITH (NOLOCK) on staff / roster / vendor reads
--                                   that drive an authorisation + write decision (dirty reads).
--                                 * HTTP codes reviewed; 500 added for unexpected errors and the
--                                   internal SQL error text is no longer exposed to the client.
--                                 * All objects schema-qualified (dbo.); CREATE OR ALTER used.
--                                 * Redundant helper variables removed; each fact is derived
--                                   once (BCNF principle - see notes below).
--                                 * Spelling corrected in comments / messages. Physical names
--                                   Niv_Duty_Roaster_Guard, roaster_id and check_int_time are
--                                   misspelt in the database itself and are kept unchanged so
--                                   the procedure still runs - rename them in a schema change.
--
-- Notes on normalisation (BCNF) - schema items to review (not changed here):
--   * Niv_Guard_Attendance.staff_id duplicates Niv_Duty_Roaster_Guard.staff_id
--     (roaster_id -> staff_id) - a transitive dependency.
--   * Niv_Guard_Attendance.status duplicates Niv_Duty_Roaster_Guard.status.
--   * Niv_Gate_Details.location stores two values (lat, long) in one JSON column
--     (not atomic); prefer latitude / longitude DECIMAL columns.
--   * @ipadd and @dinfo are validated but never stored; consider audit columns.
--   * The passphrase is hard coded; move it to a secure configuration store.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Guard_Clockin_Web]
    @guardtoken       VARCHAR(MAX),
    @ipadd            VARCHAR(100),
    @dinfo            VARCHAR(100),
    @checkinlocation  NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;   -- Any run-time error dooms the transaction; CATCH rolls it back.
    ---------------------------------------------------------------------------
    -- Configuration
    ---------------------------------------------------------------------------
    DECLARE @PassPhrase         VARCHAR(100) = 'KTS';   -- Passphrase used to decrypt stored session tokens
    DECLARE @EarlyCheckInMins   INT          = 0;       -- Minutes before shift start that check-in is allowed (0 = not before start)
    DECLARE @MaxDistanceMeters  INT          = 50;      -- Maximum distance (metres) between guard and gate for check-in
    ---------------------------------------------------------------------------
    -- Response / tracing
    -- @HttpStatus = NULL means "no outcome yet". Every step runs only while it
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
    DECLARE @Now             DATETIME   = GETDATE();
    DECLARE @Today           DATE       = CAST(@Now AS DATE);
    DECLARE @CurrentTime     TIME(0)    = CAST(@Now AS TIME(0));
    DECLARE @CheckInTimeText VARCHAR(8) = CONVERT(VARCHAR(8), @Now, 108);   -- HH:mm:ss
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
    DECLARE @DutyId        BIGINT       = 0;
    DECLARE @GateId        BIGINT       = 0;
    DECLARE @DutyStatus    VARCHAR(30)  = NULL;
    DECLARE @ShiftStart    TIME(0)      = NULL;
    DECLARE @ShiftIsActive BIT          = 0;
    DECLARE @RowsAffected  INT          = 0;
    ---------------------------------------------------------------------------
    -- Location / geofence
    ---------------------------------------------------------------------------
    DECLARE @CheckLat         DECIMAL(9,6)  = NULL;   -- Guard latitude
    DECLARE @CheckLng         DECIMAL(9,6)  = NULL;   -- Guard longitude
    DECLARE @CheckLocJson     NVARCHAR(200) = NULL;   -- Normalised guard location JSON
    DECLARE @GateLocationJson NVARCHAR(MAX) = NULL;   -- Raw gate location from Niv_Gate_Details
    DECLARE @GateLat          DECIMAL(9,6)  = NULL;
    DECLARE @GateLng          DECIMAL(9,6)  = NULL;
    DECLARE @DistanceMeters   FLOAT         = NULL;
    DECLARE @CommaPos         INT           = 0;
    ---------------------------------------------------------------------------
    -- Error capture (used by the CATCH block)
    ---------------------------------------------------------------------------
    DECLARE @ErrNumber     INT            = NULL;
    DECLARE @ErrMessage    NVARCHAR(4000) = NULL;
    DECLARE @ErrLine       INT            = NULL;
    BEGIN TRY
        -----------------------------------------------------------------------
        -- Step 1: Trim / normalise inputs
        -----------------------------------------------------------------------
        SET @guardtoken      = LTRIM(RTRIM(ISNULL(@guardtoken,      '')));
        SET @checkinlocation = LTRIM(RTRIM(ISNULL(@checkinlocation, '')));
        SET @ipadd           = LTRIM(RTRIM(ISNULL(@ipadd,           '')));
        SET @dinfo           = LTRIM(RTRIM(ISNULL(@dinfo,           '')));
        -----------------------------------------------------------------------
        -- Step 2: Required-field validation (400 Bad Request)
        -----------------------------------------------------------------------
        IF @guardtoken = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'guardtoken';
            SET @Message    = N'Invalid session.';
        END
        ELSE IF @checkinlocation = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'checkinlocation';
            SET @Message    = N'Request declined. Check-in location is required.';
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
        -----------------------------------------------------------------------
        -- Step 3: IP address format validation (422 Unprocessable Entity)
        -- Accepts dotted-quad IPv4 and textual IPv6 (full or "::" compressed).
        -- IPv4-mapped IPv6 (e.g. ::ffff:1.2.3.4) is not accepted.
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
                    IF (LEN(@ipadd) - LEN(REPLACE(@ipadd, '.', ''))) = 3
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
                    IF @ipadd NOT LIKE '%[^0-9A-Fa-f:]%'
                       AND @ipadd NOT LIKE '%:::%'
                    BEGIN
                        SET @DblColonCount = (LEN(@ipadd) - LEN(REPLACE(@ipadd, '::', ''))) / 2;
                        IF @DblColonCount = 1
                        BEGIN
                            -- Compressed form: validate the text either side of "::".
                            SET @V6Pos   = CHARINDEX('::', @ipadd);
                            SET @V6Left  = LEFT(@ipadd, @V6Pos - 1);
                            SET @V6Right = SUBSTRING(@ipadd, @V6Pos + 2, LEN(@ipadd));
                            IF @V6Left  NOT LIKE ':%'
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
                            IF @ipadd NOT LIKE ':%'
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
        -- Step 4: Parse and validate the guard's check-in location (422)
        -- Accepts JSON {"lat":..,"long":..} (or "lng") and plain "lat,long".
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            IF ISJSON(@checkinlocation) = 1
            BEGIN
                SET @CheckLat = TRY_CAST(JSON_VALUE(@checkinlocation, '$.lat') AS DECIMAL(9,6));
                SET @CheckLng = TRY_CAST(ISNULL(JSON_VALUE(@checkinlocation, '$.long'),
                                                JSON_VALUE(@checkinlocation, '$.lng')) AS DECIMAL(9,6));
            END
            ELSE
            BEGIN
                SET @CommaPos = CHARINDEX(',', @checkinlocation);
                IF @CommaPos > 1
                BEGIN
                    SET @CheckLat = TRY_CAST(LTRIM(RTRIM(LEFT(@checkinlocation, @CommaPos - 1))) AS DECIMAL(9,6));
                    SET @CheckLng = TRY_CAST(LTRIM(RTRIM(SUBSTRING(@checkinlocation, @CommaPos + 1, LEN(@checkinlocation)))) AS DECIMAL(9,6));
                END
            END
            IF @CheckLat IS NULL OR @CheckLng IS NULL
               OR @CheckLat NOT BETWEEN -90  AND 90
               OR @CheckLng NOT BETWEEN -180 AND 180
            BEGIN
                SET @HttpStatus = 422;
                SET @ErrorCode  = 'INVALID_LOCATION';
                SET @ErrorField = 'checkinlocation';
                SET @Message    = N'Request declined. Invalid check-in location.';
            END
            ELSE
            BEGIN
                -- Normalised form; this is also what is stored in the attendance row.
                SET @CheckLocJson = (SELECT @CheckLat AS lat, @CheckLng AS [long]
                                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
            END
        END
        -----------------------------------------------------------------------
        -- Step 5: Validate the web session token (401 Unauthorized / 403 Forbidden)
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
        -- Step 6: Resolve the guard profile (403 Forbidden)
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
        -- Step 7: Find today's duty roster entry and its (active) shift
        -- If the guard has several duties today, the one still ASSIGNED is
        -- preferred, then one already IN, then any other; ties go to the
        -- earliest shift.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT TOP (1)
                   @DutyId        = rg.id,
                   @GateId        = ISNULL(rg.gate_id, 0),
                   @DutyStatus    = rg.status,
                   @ShiftStart    = CAST(sm.start_time AS TIME(0)),
                   @ShiftIsActive = CASE WHEN sm.shift_id IS NULL THEN 0 ELSE 1 END
            FROM   dbo.Niv_Duty_Roaster_Guard AS rg
            LEFT JOIN dbo.Niv_Shift_Master    AS sm
                   ON  sm.shift_id   = rg.shift_id
                  AND  sm.society_id = rg.soc_id
                  AND  sm.status     = 'A'
            WHERE  rg.staff_id  = @StaffId
              AND  rg.soc_id    = @SocietyId
              AND  rg.duty_date >= @Today
              AND  rg.duty_date <  DATEADD(DAY, 1, @Today)
            ORDER BY CASE rg.status WHEN 'ASSIGNED' THEN 0 WHEN 'IN' THEN 1 ELSE 2 END,
                     sm.start_time,
                     rg.id;
            IF @DutyId = 0
            BEGIN
                SET @HttpStatus = 404;
                SET @ErrorCode  = 'DUTY_NOT_FOUND';
                SET @Message    = N'No duty is assigned to you for today.';
            END
            ELSE IF @ShiftIsActive = 0
            BEGIN
                SET @HttpStatus = 422;
                SET @ErrorCode  = 'INVALID_SHIFT';
                SET @Message    = N'The assigned shift is invalid or inactive.';
            END
            ELSE IF @DutyStatus = 'IN'
            BEGIN
                SET @HttpStatus = 409;
                SET @ErrorCode  = 'ALREADY_CHECKED_IN';
                SET @Message    = N'You have already checked in to this shift.';
            END
            ELSE IF @DutyStatus = 'COMPLETED'
            BEGIN
                SET @HttpStatus = 409;
                SET @ErrorCode  = 'SHIFT_COMPLETED';
                SET @Message    = N'Your shift is already completed.';
            END
            ELSE IF ISNULL(@DutyStatus, '') <> 'ASSIGNED'
            BEGIN
                SET @HttpStatus = 409;
                SET @ErrorCode  = 'DUTY_NOT_CHECK_IN_ELIGIBLE';
                SET @Message    = N'Check-in is not allowed for the current duty status.';
            END
            ELSE IF DATEDIFF(MINUTE, @CurrentTime, @ShiftStart) > @EarlyCheckInMins
            BEGIN
                -- Too early: shift start is still further away than the allowed window.
                -- (Overnight shifts that begin before midnight are not handled here.)
                SET @HttpStatus = 422;
                SET @ErrorCode  = 'CHECK_IN_TOO_EARLY';
                SET @Message    = N'Check-in is not allowed yet. Your shift starts at '
                                + CONVERT(NVARCHAR(5), @ShiftStart, 108) + N'.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 8: Geofence - guard must be within @MaxDistanceMeters of the gate
        -- Gate location is JSON {"lat":..,"long":..}. A missing gate, or a legacy
        -- plain-text location, fails the request (422) instead of skipping the
        -- check, so the radius rule can never be bypassed.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT TOP (1)
                   @GateLocationJson = gd.location
            FROM   dbo.Niv_Gate_Details AS gd WITH (NOLOCK)
            WHERE  gd.soc_id  = @SocietyId
              AND  gd.gate_id = @GateId
              AND  gd.status  = 'A'
            ORDER BY gd.gate_id;
            IF ISJSON(@GateLocationJson) = 1
            BEGIN
                SET @GateLat = TRY_CAST(JSON_VALUE(@GateLocationJson, '$.lat')  AS DECIMAL(9,6));
                SET @GateLng = TRY_CAST(JSON_VALUE(@GateLocationJson, '$.long') AS DECIMAL(9,6));
            END
            IF @GateLat IS NULL OR @GateLng IS NULL
               OR @GateLat NOT BETWEEN -90  AND 90
               OR @GateLng NOT BETWEEN -180 AND 180
            BEGIN
                SET @HttpStatus = 422;
                SET @ErrorCode  = 'GATE_LOCATION_NOT_CONFIGURED';
                SET @Message    = N'The location of your assigned gate is not configured. Please contact your supervisor.';
            END
            ELSE
            BEGIN
                -- geography::Point takes (latitude, longitude, SRID); STDistance returns metres for SRID 4326.
                SET @DistanceMeters = geography::Point(@CheckLat, @CheckLng, 4326)
                                          .STDistance(geography::Point(@GateLat, @GateLng, 4326));
                IF @DistanceMeters > @MaxDistanceMeters
                BEGIN
                    SET @HttpStatus = 403;
                    SET @ErrorCode  = 'OUTSIDE_DUTY_LOCATION';
                    SET @ErrorField = 'checkinlocation';
                    SET @Message    = N'You are not at your duty location. You are '
                                    + CONVERT(NVARCHAR(20), CAST(ROUND(@DistanceMeters, 0) AS INT))
                                    + N' m from the gate; check-in is allowed within '
                                    + CONVERT(NVARCHAR(10), @MaxDistanceMeters) + N' m.';
                END
            END
        END
        -----------------------------------------------------------------------
        -- Step 9: Record the check-in (single transaction)
        -- The roster row is flipped ASSIGNED -> IN first. If another request got
        -- there first, @@ROWCOUNT is 0 and nothing is inserted, so a double tap
        -- cannot create two attendance rows.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            BEGIN TRANSACTION;
            UPDATE dbo.Niv_Duty_Roaster_Guard WITH (ROWLOCK)
            SET    status = 'IN'
            WHERE  id     = @DutyId
              AND  status = 'ASSIGNED';
            SET @RowsAffected = @@ROWCOUNT;
            IF @RowsAffected = 0
            BEGIN
                ROLLBACK TRANSACTION;
                SET @HttpStatus = 409;
                SET @ErrorCode  = 'ALREADY_CHECKED_IN';
                SET @Message    = N'You have already checked in to this shift.';
            END
            ELSE
            BEGIN
                -- check_out_time uses the '00:00:00' placeholder as before; switch to
                -- NULL if the column allows it. (check_int_time is the physical column name.)
                INSERT INTO dbo.Niv_Guard_Attendance WITH (ROWLOCK)
                       (staff_id, roaster_id, check_int_time, check_out_time,
                        check_in_method, check_in_location, status, check_in_date)
                VALUES (@StaffId, @DutyId, @CheckInTimeText, '00:00:00',
                        'MOBILE', @CheckLocJson, 'IN', @Today);
                COMMIT TRANSACTION;
            END
        END
        -----------------------------------------------------------------------
        -- Step 10: Success payload (201 Created)
        -- Internal identifiers are intentionally not exposed to the client.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SET @HttpStatus = 201;
            SET @Message    = N'Check-in recorded successfully.';
            SET @DataJson = (
                SELECT CONVERT(VARCHAR(10), @Today, 23)    AS dutyDate,        -- yyyy-MM-dd
                       @CheckInTimeText                    AS checkInTime,     -- HH:mm:ss
                       'WEB'                            AS checkInMethod,
                       'IN'                                AS dutyStatus,
                       ROUND(@DistanceMeters, 1)           AS distanceMeters
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            );
        END
    END TRY
    BEGIN CATCH
        -----------------------------------------------------------------------
        -- Unexpected error: capture details first, then roll back, then log.
        -----------------------------------------------------------------------
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        -- XACT_STATE() = -1 means the transaction is doomed and can only be rolled back.
        IF XACT_STATE() <> 0
        BEGIN
            ROLLBACK TRANSACTION;
        END
        -- Log after the rollback so the log row survives. A failure while logging
        -- must never hide the original error from the caller.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@TraceId, @ProcName, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Intentionally empty: logging is best effort.
            SET @ErrNumber = @ErrNumber;
        END CATCH
        SET @HttpStatus = 500;
        SET @ErrorCode  = 'INTERNAL_ERROR';
        SET @ErrorField = NULL;
        SET @DataJson   = NULL;
        -- Internal SQL error text is never returned to the client; use the traceId to find it in the log.
        SET @Message    = N'An unexpected error occurred. Please try again or contact support with the trace id.';
    END CATCH
    ---------------------------------------------------------------------------
    -- Build the JSON response (always reached, success or failure)
    ---------------------------------------------------------------------------
    IF @HttpStatus IS NULL
    BEGIN
        -- Safety net: no step set an outcome, which should never happen.
        SET @HttpStatus = 500;
        SET @ErrorCode  = 'INTERNAL_ERROR';
        SET @Message    = N'An unexpected error occurred. Please try again or contact support with the trace id.';
    END
    IF @HttpStatus >= 400
    BEGIN
        SET @ErrorJson = (
            SELECT @ErrorCode  AS code,
                   @ErrorField AS field
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    SET @MetaJson = (
        SELECT @TraceId AS traceId,
               CONVERT(VARCHAR(23), SYSUTCDATETIME(), 126) + 'Z' AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    SET @ResponseJson = (
        SELECT CASE WHEN @HttpStatus BETWEEN 200 AND 299 THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS success,
               @HttpStatus              AS [status],
               @Message                 AS [message],
               JSON_QUERY(@DataJson)    AS [data],
               JSON_QUERY(@ErrorJson)   AS [error],
               JSON_QUERY(@MetaJson)    AS [meta]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @HttpStatus   AS http_status,
           @ResponseJson AS response;
END
GO
