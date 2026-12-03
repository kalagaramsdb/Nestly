/****** Object:  StoredProcedure [dbo].[USP_Guard_Clockin]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 29/10/2026
-- Modified:    Venkata Ramana - 29/10/2026 - Full rewrite (see Change Log below)
-- Modified:    Venkata Ramana - 30/10/2026 - 50 metre geofence check (see Change Log below)
-- Description: Guard shift check-in (clock-in).
--              Validates the request inputs and the guard's session, confirms the
--              guard profile is active, finds today's duty roster entry and checks
--              that the shift can be started. The guard must also be within
--              @MaxDistanceMeters (50 m) of the gate assigned to the duty.
--              It then marks the roster entry as 'IN' and writes an attendance
--              record, both inside one transaction.
--              Any unexpected failure is rolled back, logged to dbo.Niv_Error_Log
--              and returned as a generic 500 response carrying a trace id.
--
-- Parameters:
--   @guardtoken       Raw guard session token issued at login.
--   @ipadd            Client IPv4/IPv6 address (validated for format).
--   @dinfo            Client device information (required, currently validated only).
--   @checkinlocation  Guard's current location captured by the app. Accepted formats:
--                       JSON  : {"lat":17.385044,"long":78.486671}
--                       Text  : 17.385044,78.486671
--                     The gate location in Niv_Gate_Details.location is stored as the
--                     JSON form {"lat":..,"long":..}.
--
-- Returns:     One row, one column (ResponseJson), a JSON envelope:
--              {
--                "success": true | false,
--                "status":  <HTTP status code>,
--                "message": "<human readable message>",
--                "data":    { ... } | null,
--                "error":   { "code": "<MACHINE_CODE>", "field": "<input name>" } | null,
--                "meta":    { "traceId": "<guid>", "timestamp": "<UTC ISO-8601>" }
--              }
--
--              Success data example:
--              { "dutyDate": "2026-10-30", "checkInTime": "09:58:12",
--                "checkInMethod": "MOBILE", "dutyStatus": "IN", "distanceMeters": 12.4 }
--
--              HTTP status codes used
--                201 Created               Check-in recorded
--                400 Bad Request           Missing/blank input
--                401 Unauthorized          Session missing, invalid, expired or revoked
--                403 Forbidden             Guard profile / vendor contract not active,
--                                          or guard is outside the allowed gate radius
--                404 Not Found             No duty assigned for today
--                409 Conflict              Already checked in / shift completed /
--                                          duty not in a check-in-able state
--                422 Unprocessable Entity  Invalid IP / location format, invalid shift,
--                                          too early, gate location not configured
--                500 Internal Server Error Unexpected failure (logged, see traceId)
--
-- Change Log
--   30/10/2026  Venkata Ramana
--     - NEW: geofence rule. Check-in is allowed only when the guard is within
--       @MaxDistanceMeters (50 m) of the gate assigned to today's duty. Distance is
--       calculated with geography::STDistance (SRID 4326, result in metres).
--     - Gate location is now read as JSON {"lat":..,"long":..} from
--       Niv_Gate_Details.location (the format written by USP_Admin_Add_Gate).
--     - @checkinlocation is now parsed and validated (JSON or "lat,long" text;
--       lat -90..90, long -180..180). Invalid input returns 422 INVALID_LOCATION.
--       The old exact-string comparison of gate location vs check-in location was
--       removed because a GPS fix never matches to the exact character.
--     - BUG: the location-mismatch branch returned ALREADY_CHECKED_IN. It now returns
--       403 OUTSIDE_DUTY_LOCATION with the distance and allowed radius in the message.
--     - BUG: if the gate row was not found (or the duty had no gate), the old
--       comparison was against NULL, was never true, and the location check was
--       silently skipped. This now returns 422 GATE_LOCATION_NOT_CONFIGURED, so a
--       missing or non-JSON (legacy plain-text) gate location can no longer bypass
--       the check.
--     - The location check runs after all duty-status checks (so the guard gets the
--       more specific message first) and BEFORE the transaction starts.
--     - Added distanceMeters to the success data. Attendance now stores the normalised
--       JSON of the check-in location ({"lat":..,"long":..}) in check_in_location.
--     - Added @MaxDistanceMeters configuration variable (change here to alter the radius).
--     - Renamed @gateid -> @GateId and @retrivedgatelocation -> @GateLocationJson;
--       commented-out lines in the success JSON left as they were.
--
--   29/10/2026  Venkata Ramana
--     - Added try/catch, explicit transaction (XACT_ABORT ON) and error logging to
--       dbo.Niv_Error_Log (trace_id is returned to the caller in meta.traceId).
--     - Response is now a standard JSON envelope instead of an unstructured/
--       template SELECT. Removed the leftover template line
--       "SELECT <@Param1, sysname, @p1>, <@Param2, sysname, @p2>" (invalid syntax).
--     - Replaced non-standard/mixed codes (e.g. 412 for a bad IP) with standard
--       HTTP status codes. @StatusCode renamed @HttpStatus; @ErrorCode is now the
--       machine-readable code only.
--     - BUG: @FnErrorCode, @FnErrorMsg and @ErrorField were used but never
--       declared. Declared them, and stopped writing the function's ErrorCode
--       straight into the status variable.
--     - BUG: duty_date = GETDATE() compared a date to a date+time, so it almost
--       never matched. Now uses a sargable date-range predicate on today's date.
--     - BUG: the shift-time check was inverted (blocked check-in AFTER the shift
--       start time). It now blocks check-in BEFORE the shift start (optional early
--       window via @EarlyCheckInMins) and compares TIME values, not strings.
--     - BUG: 'ELSE IF' chain re-ran later checks even after an earlier error and
--       overwrote the first error. Every step is now guarded by
--       IF @HttpStatus IS NULL so the first failure wins.
--     - BUG: a duty status other than ASSIGNED / IN / COMPLETED (e.g. CANCELLED)
--       fell through and returned success without writing anything. Now returns 409.
--     - BUG: a missing roster row produced the misleading "invalid shift" message.
--       Now returns 404 "No duty assigned for today".
--     - BUG: race condition - two quick taps could insert two attendance rows.
--       The roster row is now updated first with "AND status = 'ASSIGNED'" and
--       @@ROWCOUNT is checked inside the transaction.
--     - BUG: the staff lookup ran even when the session was invalid. It is now
--       skipped unless the session was validated.
--     - BUG: missing space in the "starts at" message; IPv6 groups such as
--       ":1::2" and "1::2:" were wrongly accepted (leading/trailing colon now
--       rejected on the correct half).
--     - Normalized: vendor-contract check and guard-profile check merged into one
--       query; roster + shift master read in one query; duplicate staff lookups
--       removed; redundant IPv4 pattern tests removed; unused variables removed
--       (OTP, refresh-token, session-creation helpers, contract variables, etc.).
--     - Fixed misspelt words in messages and comments (e.g. "Checkin", "You shift").
--
-- Known items (schema names left unchanged on purpose - renaming needs a DB change)
--     - Table Niv_Duty_Roaster_Guard ("Roaster" -> Roster) and column
--       Niv_Guard_Attendance.check_int_time (-> check_in_time) are misspelt in the
--       schema itself.
--     - @ipadd and @dinfo are validated but not stored; add them to the attendance
--       insert if Niv_Guard_Attendance has columns for them.
--     - @PassPhrase is hard-coded; move it to secure configuration when possible.
--     - Niv_Guard_Attendance.check_in_location must be wide enough for the JSON
--       (e.g. NVARCHAR(200)).
--     - Gates created before the JSON change have plain-text locations; update them to
--       {"lat":..,"long":..} or guards on those gates will get 422
--       GATE_LOCATION_NOT_CONFIGURED.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Guard_Clockin]
    @guardtoken       VARCHAR(MAX),
    @ipadd            VARCHAR(100),
    @dinfo            VARCHAR(100),
    @checkinlocation  NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;      -- Any runtime error dooms the transaction and rolls it back.
    ---------------------------------------------------------------------------
    -- Configuration
    ---------------------------------------------------------------------------
    DECLARE @PassPhrase         VARCHAR(100) = 'KTS';   -- Passphrase used to decrypt stored session tokens
    DECLARE @EarlyCheckInMins   INT          = 0;       -- Minutes before shift start that check-in is allowed (0 = not before start)
    DECLARE @MaxDistanceMeters  INT          = 50;      -- Max distance (metres) between guard and gate for check-in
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
    DECLARE @ShiftId       BIGINT       = 0;
    DECLARE @GateId        BIGINT       = 0;
    DECLARE @DutyStatus    VARCHAR(30)  = NULL;
    DECLARE @ShiftStart    TIME(0)      = NULL;
    DECLARE @ShiftIsActive BIT          = 0;
    DECLARE @RowsAffected  INT          = 0;
    DECLARE @AttendanceId  BIGINT       = NULL;
    ---------------------------------------------------------------------------
    -- Location / geofence
    ---------------------------------------------------------------------------
    DECLARE @CheckLat         DECIMAL(9,6)  = NULL;   -- guard latitude
    DECLARE @CheckLng         DECIMAL(9,6)  = NULL;   -- guard longitude
    DECLARE @CheckLocJson     NVARCHAR(200) = NULL;   -- normalised guard location JSON
    DECLARE @GateLocationJson NVARCHAR(MAX) = NULL;   -- raw gate location from Niv_Gate_Details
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
    DECLARE @ErrorLogged   BIT            = 0;
    BEGIN TRY
        -----------------------------------------------------------------------
        -- Step 1: Sanitize inputs (trim, NULL -> empty string)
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
        -- Step 3b: Parse and validate the guard's check-in location (422)
        -- Accepts {"lat":17.385044,"long":78.486671} or "17.385044,78.486671".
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
                -- Normalised form, also what is stored in the attendance row.
                SET @CheckLocJson = (SELECT @CheckLat AS lat, @CheckLng AS [long]
                                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
            END
        END
        -----------------------------------------------------------------------
        -- Step 4: Validate the guard session (401 / 403)
        -- dbo.fn_ValidateVendorSession always returns exactly one row.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT @VendorId     = v.VendorId,
                   @SocietyId    = v.SocId,
                   @FnErrorCode  = v.ErrorCode,
                   @FnErrorMsg   = v.ErrorMsg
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
            WHERE  sd.vendor_id       = @VendorId
              AND  sd.soc_id          = @SocietyId
              AND  sd.staff_type      = 'G'
              AND  sd.status          = 'A'
              AND  v.contract_status  = 'A'
            ORDER BY sd.staff_id;
            IF @StaffId = 0
            BEGIN
                SET @HttpStatus = 403;
                SET @ErrorCode  = 'GUARD_PROFILE_INACTIVE';
                SET @Message    = N'Guard profile is not in an active state.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 6: Find today's duty roster entry and its (active) shift
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT TOP (1)
                   @DutyId        = rg.id,
                   @ShiftId       = rg.shift_id,
                   @GateId        = ISNULL(rg.gate_id, 0),
                   @DutyStatus    = rg.status,
                   @ShiftStart    = CAST(sm.start_time AS TIME(0)),
                   @ShiftIsActive = CASE WHEN sm.shift_id IS NULL THEN 0 ELSE 1 END
            FROM   Niv_Duty_Roaster_Guard AS rg WITH (NOLOCK)
            LEFT JOIN Niv_Shift_Master    AS sm WITH (NOLOCK)
                   ON  sm.shift_id   = rg.shift_id
                  AND  sm.society_id = rg.soc_id
                  AND  sm.status     = 'A'
            WHERE  rg.staff_id  = @StaffId
              AND  rg.soc_id    = @SocietyId
              AND  rg.duty_date >= @Today
              AND  rg.duty_date <  DATEADD(DAY, 1, @Today)
            ORDER BY rg.id;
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
        -- Step 6b: Geofence - guard must be within @MaxDistanceMeters of the gate
        -- Gate location is JSON {"lat":..,"long":..}. A missing gate, or a legacy
        -- plain-text location, fails the request (422) instead of skipping the
        -- check, so the radius rule can never be bypassed.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT TOP (1)
                   @GateLocationJson = gd.location
            FROM   Niv_Gate_Details AS gd WITH (NOLOCK)
            WHERE  gd.soc_id  = @SocietyId
              AND  gd.gate_id = @GateId
              AND  gd.status  = 'A';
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
        -- Step 7: Record the check-in (single transaction)
        -- The roster row is flipped ASSIGNED -> IN first. If another request got
        -- there first, @@ROWCOUNT is 0 and nothing is inserted, so a double tap
        -- cannot create two attendance rows.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            BEGIN TRANSACTION;
            UPDATE Niv_Duty_Roaster_Guard WITH (ROWLOCK)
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
                -- NULL if the column allows it.
                INSERT INTO Niv_Guard_Attendance WITH (ROWLOCK)
                       (staff_id, roaster_id, check_int_time, check_out_time,
                        check_in_method, check_in_location, status, check_in_date)
                VALUES (@StaffId, @DutyId, @CheckInTimeText, '00:00:00',
                        'MOBILE', @CheckLocJson, 'IN' , CONVERT(DATE, GETDATE()));
                SET @AttendanceId = CAST(SCOPE_IDENTITY() AS BIGINT);
                COMMIT TRANSACTION;
            END
        END
        -----------------------------------------------------------------------
        -- Step 8: Success response (201 Created)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SET @HttpStatus = 201;
            SET @Message    = N'Check-in recorded successfully.';
            SET @DataJson = (
                SELECT --@AttendanceId                       AS attendanceId,
                       --@DutyId                             AS dutyId,
                       --@ShiftId                            AS shiftId,
                       --@StaffId                            AS staffId,
                       --@SocietyId                          AS societyId,
                       CONVERT(VARCHAR(10), @Today, 23)    AS dutyDate,        -- yyyy-MM-dd
                       @CheckInTimeText                    AS checkInTime,     -- HH:mm:ss
                       'MOBILE'                            AS checkInMethod,
                       'IN'                                AS dutyStatus,
                       ROUND(@DistanceMeters, 1)           AS distanceMeters
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            );
        END
    END TRY
    BEGIN CATCH
        -- Capture error details first (they are lost once another TRY/CATCH runs).
        SELECT @ErrNumber  = ERROR_NUMBER(),
               @ErrMessage = ERROR_MESSAGE(),
               @ErrLine    = ERROR_LINE();
        -- Roll back anything still open so the log insert below is not undone.
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        -- Log the failure. A logging failure must never hide the original error.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@TraceId, @ProcName, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
            SET @ErrorLogged = 1;
        END TRY
        BEGIN CATCH
            SET @ErrorLogged = 0;   -- Swallowed on purpose; the 500 response below is still returned.
        END CATCH
        -- Do not leak internal details to the client; give a trace id instead.
        SET @HttpStatus = 500;
        SET @ErrorCode  = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField = NULL;
        SET @DataJson   = NULL;
        SET @Message    = N'An unexpected error occurred. Please try again or contact support with the trace id.';
    END CATCH
    ---------------------------------------------------------------------------
    -- Build the single JSON response (one exit point for every outcome)
    ---------------------------------------------------------------------------
    IF @HttpStatus NOT BETWEEN 200 AND 299
    BEGIN
        SET @ErrorJson = (
            SELECT @ErrorCode  AS code,
                   @ErrorField AS field
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    SET @ResponseJson = (
        SELECT CAST(CASE WHEN @HttpStatus BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS [success],
               @HttpStatus                                                              AS [status],
               @Message                                                                 AS [message],
               JSON_QUERY(@DataJson)                                                    AS [data],
               JSON_QUERY(@ErrorJson)                                                   AS [error],
               @TraceId                                                                 AS [meta.traceId],
               CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z'                        AS [meta.timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS ResponseJson;
END
GO
