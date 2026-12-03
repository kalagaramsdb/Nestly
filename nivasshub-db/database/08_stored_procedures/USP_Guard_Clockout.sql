/****** Object:  StoredProcedure [dbo].[USP_Guard_Clockout]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 31/10/2026
-- Modified:    Venkata Ramana - 31/10/2026 - Reviewed and rewritten (see Change Log below)
-- Modified:
-- Description: Guard shift check-out (clock-out).
--              Validates the request inputs and the guard's session, confirms the
--              guard profile is active, finds today's duty roster entry and checks
--              that the guard has an open check-in for it (duty status 'IN').
--              The guard must be within @MaxDistanceMeters (50 m) of the gate
--              assigned to the duty. It then marks the roster entry as 'COMPLETED'
--              and closes the attendance record, both inside one transaction.
--              Any unexpected failure is rolled back, logged to dbo.Niv_Error_Log
--              and returned as a generic 500 response carrying a trace id.
--
-- Parameters:
--   @guardtoken        Raw guard session token issued at login.
--   @ipadd             Client IPv4/IPv6 address (validated for format).
--   @dinfo             Client device information (required, currently validated only).
--   @checkoutlocation  Guard's current location captured by the app. Accepted formats:
--                        JSON  : {"lat":17.385044,"long":78.486671}
--                        Text  : 17.385044,78.486671
--                      The gate location in Niv_Gate_Details.location is stored as
--                      JSON {"lat":..,"long":..}.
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
--              { "dutyDate": "2026-10-31", "checkOutTime": "18:02:44",
--                "dutyStatus": "COMPLETED", "distanceMeters": 12.4 }
--
--              HTTP status codes used
--                200 OK                    Check-out recorded
--                400 Bad Request           Missing/blank input
--                401 Unauthorized          Session missing, invalid, expired or revoked
--                403 Forbidden             Guard profile / vendor contract not active,
--                                          or guard is outside the allowed gate radius
--                404 Not Found             No duty assigned for today / no open check-in
--                409 Conflict              Not checked in / already checked out /
--                                          duty not in a check-out-able state
--                422 Unprocessable Entity  Invalid IP / location format, invalid shift,
--                                          gate location not configured
--                500 Internal Server Error Unexpected failure (logged, see traceId)
--
-- Change Log
--   31/10/2026  Venkata Ramana
--     - Procedure created from the check-in procedure (USP_Guard_Clockin) and reviewed.
--     - BUG: the roster update used "status = 'ASSIGNED'" but a guard who has checked in
--       is 'IN', so the update matched 0 rows and every check-out failed with
--       ALREADY_CHECKED_OUT. It now updates "WHERE status = 'IN'" (IN -> COMPLETED).
--     - BUG: the duty-status checks were copied from check-in and were inverted.
--       "ASSIGNED" correctly means "not checked in", but the final catch-all tested
--       "<> 'ASSIGNED'" (which is also true for 'IN', the one valid status). It now
--       tests "<> 'IN'" and returns 409 DUTY_NOT_CHECK_OUT_ELIGIBLE.
--     - BUG: SCOPE_IDENTITY() was read after an UPDATE (it only works after an INSERT),
--       so @AttendanceId was always NULL. The attendance id is now read in the lookup
--       step and the attendance row is updated by that id.
--     - BUG: the attendance lookup result (@vendorattendanceid) was never checked. If no
--       open attendance row existed, the procedure still completed the roster entry.
--       It now returns 404 ATTENDANCE_NOT_FOUND. Variable renamed @AttendanceId.
--     - BUG: the attendance update did not check @@ROWCOUNT. It now does; if no row was
--       closed the whole transaction is rolled back (409 ALREADY_CHECKED_OUT).
--     - BUG: attendance lookup and update filtered on check_in_date = today, which fails
--       for a check-in recorded just before midnight. The roster id (roaster_id) already
--       identifies the duty, so the date filter was removed.
--     - BUG: no response was returned and the script ended with the invalid template line
--       "SELECT <@Param1, sysname, @p1>, <@Param2, sysname, @p2>" (syntax error).
--       Replaced with the standard JSON envelope.
--     - BUG: wrong error field / text copied from check-in ('checkinlocation',
--       "Invalid check-in location", "check-in is allowed within", "Check-in is not
--       allowed ...", "checked out to this shift"). All now refer to check-out.
--     - BUG: the "not checked in" message contained a broken quote:
--       N'You didn''didn''t checked in to this shift.'. Corrected.
--     - Added TRY/CATCH, explicit transaction (XACT_ABORT ON) and error logging to
--       dbo.Niv_Error_Log (trace_id is returned to the caller in meta.traceId).
--     - Replaced the success status with plain HTTP 200 (a check-out updates existing
--       data and does not create a resource).
--     - Removed unused variables and settings (@EarlyCheckInMins, @CurrentTime, @ShiftId,
--       @ShiftStart, @DutyStatus text variants, unused commented lines).
--     - Corrected misspelt words in messages and comments.
--     - Indentation normalised; every step guarded by IF @HttpStatus IS NULL so the
--       first failure wins.
--
-- Known items (schema names left unchanged on purpose - renaming needs a DB change)
--     - Table Niv_Duty_Roaster_Guard ("Roaster" -> Roster) and column
--       Niv_Guard_Attendance.roaster_id (-> roster_id) are misspelt in the schema itself.
--     - The check-out location is validated but not stored; add it to the attendance
--       update if Niv_Guard_Attendance has a check_out_location column.
--     - @ipadd and @dinfo are validated but not stored.
--     - @PassPhrase is hard-coded; move it to secure configuration when possible.
--     - Duty is looked up by today's date, so a night shift that is checked out after
--       midnight will not find its roster row.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Guard_Clockout]
    @guardtoken        VARCHAR(MAX),
    @ipadd             VARCHAR(100),
    @dinfo             VARCHAR(100),
    @checkoutlocation  NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;      -- Any runtime error dooms the transaction and rolls it back.
    ---------------------------------------------------------------------------
    -- Configuration
    ---------------------------------------------------------------------------
    DECLARE @PassPhrase         VARCHAR(100) = 'KTS';   -- Passphrase used to decrypt stored session tokens
    DECLARE @MaxDistanceMeters  INT          = 50;      -- Max distance (metres) between guard and gate for check-out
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
    DECLARE @Now              DATETIME   = GETDATE();
    DECLARE @Today            DATE       = CAST(@Now AS DATE);
    DECLARE @CheckOutTimeText VARCHAR(8) = CONVERT(VARCHAR(8), @Now, 108);   -- HH:mm:ss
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
    DECLARE @ShiftIsActive BIT          = 0;
    DECLARE @RowsAffected  INT          = 0;
    DECLARE @AttendanceId  BIGINT       = 0;
    ---------------------------------------------------------------------------
    -- Location / geofence
    ---------------------------------------------------------------------------
    DECLARE @CheckLat         DECIMAL(9,6)  = NULL;   -- guard latitude
    DECLARE @CheckLng         DECIMAL(9,6)  = NULL;   -- guard longitude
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
    BEGIN TRY
        -----------------------------------------------------------------------
        -- Step 1: Sanitize inputs (trim, NULL -> empty string)
        -----------------------------------------------------------------------
        SET @guardtoken       = LTRIM(RTRIM(ISNULL(@guardtoken,       '')));
        SET @checkoutlocation = LTRIM(RTRIM(ISNULL(@checkoutlocation, '')));
        SET @ipadd            = LTRIM(RTRIM(ISNULL(@ipadd,            '')));
        SET @dinfo            = LTRIM(RTRIM(ISNULL(@dinfo,            '')));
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
        ELSE IF @checkoutlocation = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'checkoutlocation';
            SET @Message    = N'Request declined. Check-out location is required.';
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
        -- Step 3b: Parse and validate the guard's check-out location (422)
        -- Accepts {"lat":17.385044,"long":78.486671} or "17.385044,78.486671".
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            IF ISJSON(@checkoutlocation) = 1
            BEGIN
                SET @CheckLat = TRY_CAST(JSON_VALUE(@checkoutlocation, '$.lat') AS DECIMAL(9,6));
                SET @CheckLng = TRY_CAST(ISNULL(JSON_VALUE(@checkoutlocation, '$.long'),
                                                JSON_VALUE(@checkoutlocation, '$.lng')) AS DECIMAL(9,6));
            END
            ELSE
            BEGIN
                SET @CommaPos = CHARINDEX(',', @checkoutlocation);
                IF @CommaPos > 1
                BEGIN
                    SET @CheckLat = TRY_CAST(LTRIM(RTRIM(LEFT(@checkoutlocation, @CommaPos - 1))) AS DECIMAL(9,6));
                    SET @CheckLng = TRY_CAST(LTRIM(RTRIM(SUBSTRING(@checkoutlocation, @CommaPos + 1, LEN(@checkoutlocation)))) AS DECIMAL(9,6));
                END
            END
            IF @CheckLat IS NULL OR @CheckLng IS NULL
               OR @CheckLat NOT BETWEEN -90  AND 90
               OR @CheckLng NOT BETWEEN -180 AND 180
            BEGIN
                SET @HttpStatus = 422;
                SET @ErrorCode  = 'INVALID_LOCATION';
                SET @ErrorField = 'checkoutlocation';
                SET @Message    = N'Request declined. Invalid check-out location.';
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
        -- One query checks that the vendor contract is active AND that an
        -- active guard (staff_type = 'G') exists for this vendor and society.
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
        -- Step 6: Find today's duty roster entry and check it can be checked out
        -- Valid status for check-out is 'IN' (checked in, not yet checked out).
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT TOP (1)
                   @DutyId        = rg.id,
                   @GateId        = ISNULL(rg.gate_id, 0),
                   @DutyStatus    = rg.status,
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
            ELSE IF @DutyStatus = 'ASSIGNED'
            BEGIN
                SET @HttpStatus = 409;
                SET @ErrorCode  = 'SHIFT_NOT_STARTED';
                SET @Message    = N'You have not checked in to this shift.';
            END
            ELSE IF @DutyStatus = 'COMPLETED'
            BEGIN
                SET @HttpStatus = 409;
                SET @ErrorCode  = 'ALREADY_CHECKED_OUT';
                SET @Message    = N'You have already checked out of this shift.';
            END
            ELSE IF ISNULL(@DutyStatus, '') <> 'IN'
            BEGIN
                SET @HttpStatus = 409;
                SET @ErrorCode  = 'DUTY_NOT_CHECK_OUT_ELIGIBLE';
                SET @Message    = N'Check-out is not allowed for the current duty status.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 7: Geofence - guard must be within @MaxDistanceMeters of the gate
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
                    SET @ErrorField = 'checkoutlocation';
                    SET @Message    = N'You are not at your duty location. You are '
                                    + CONVERT(NVARCHAR(20), CAST(ROUND(@DistanceMeters, 0) AS INT))
                                    + N' m from the gate; check-out is allowed within '
                                    + CONVERT(NVARCHAR(10), @MaxDistanceMeters) + N' m.';
                END
            END
        END
        -----------------------------------------------------------------------
        -- Step 8: Find the open attendance record for this duty (404)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT TOP (1)
                   @AttendanceId = ga.staff_attendance_id
            FROM   Niv_Guard_Attendance AS ga WITH (NOLOCK)
            WHERE  ga.staff_id   = @StaffId
              AND  ga.roaster_id = @DutyId
              AND  ga.status     = 'IN'
            ORDER BY ga.staff_attendance_id DESC;
            IF @AttendanceId = 0
            BEGIN
                SET @HttpStatus = 404;
                SET @ErrorCode  = 'ATTENDANCE_NOT_FOUND';
                SET @Message    = N'No open check-in was found for this shift.';
            END
        END
        -----------------------------------------------------------------------
        -- Step 9: Record the check-out (single transaction)
        -- The roster row is flipped IN -> COMPLETED first. If another request got
        -- there first, @@ROWCOUNT is 0 and nothing else is changed, so a double
        -- tap cannot close the attendance twice.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            BEGIN TRANSACTION;
            UPDATE Niv_Duty_Roaster_Guard WITH (ROWLOCK)
            SET    status = 'COMPLETED'
            WHERE  id     = @DutyId
              AND  status = 'IN';
            SET @RowsAffected = @@ROWCOUNT;
            IF @RowsAffected = 0
            BEGIN
                ROLLBACK TRANSACTION;
                SET @HttpStatus = 409;
                SET @ErrorCode  = 'ALREADY_CHECKED_OUT';
                SET @Message    = N'You have already checked out of this shift.';
            END
            ELSE
            BEGIN
                UPDATE Niv_Guard_Attendance WITH (ROWLOCK)
                SET    check_out_time = @CheckOutTimeText,
                       check_out_location = @checkoutlocation,
                       status         = 'COMPLETED'
                WHERE  staff_attendance_id = @AttendanceId
                  AND  status              = 'IN';
                SET @RowsAffected = @@ROWCOUNT;
                IF @RowsAffected = 0
                BEGIN
                    -- Attendance was closed by another request: undo the roster change too.
                    ROLLBACK TRANSACTION;
                    SET @HttpStatus = 409;
                    SET @ErrorCode  = 'ALREADY_CHECKED_OUT';
                    SET @Message    = N'You have already checked out of this shift.';
                END
                ELSE
                BEGIN
                    COMMIT TRANSACTION;
                END
            END
        END
        -----------------------------------------------------------------------
        -- Step 10: Success response (200 OK)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SET @HttpStatus = 200;
            SET @Message    = N'Check-out recorded successfully.';
            SET @DataJson = (
                SELECT CONVERT(VARCHAR(10), @Today, 23)    AS dutyDate,        -- yyyy-MM-dd
                       @CheckOutTimeText                   AS checkOutTime,    -- HH:mm:ss
                       'COMPLETED'                         AS dutyStatus,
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
        END TRY
        BEGIN CATCH
            -- Intentionally empty: logging is best-effort; the 500 response is still returned.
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
