/****** Object:  StoredProcedure [dbo].[USP_Guard_Clockout_Web]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  2026-11-08
-- Modified:     Venkata Ramana
-- Modified:     2026-11-09 - Refactor, bug fixes, JSON envelope, TRY/CATCH, error logging
-- Description:  Web check-out for a security guard.
--               Flow: validate input -> validate IP -> parse location ->
--               validate session -> resolve guard -> find today's duty ->
--               geofence check -> find open attendance -> record check-out.
--               Every step runs only while @HttpStatus is still NULL, so the
--               first failure is the one returned.
--
-- Parameters:
--   @guardtoken        Encrypted session token issued to the guard (web).
--   @ipadd             Client IP address (IPv4 or IPv6, textual form).
--   @dinfo             Client device information.
--   @checkoutlocation  Guard location: {"lat":17.385044,"long":78.486671}
--                      or "17.385044,78.486671".
--
-- Returns:      One row, two columns:
--                 http_status    INT            HTTP status code for the API layer
--                 response_json  NVARCHAR(MAX)  JSON envelope (see below)
--
--               Success (200):
--               {
--                 "success": true, "status": 200,
--                 "message": "Check-out recorded successfully.",
--                 "data": { "dutyDate":"2026-11-09", "checkOutTime":"18:00:05",
--                           "dutyStatus":"COMPLETED", "distanceMeters":12.3 },
--                 "error": null,
--                 "meta": { "traceId":"<guid>", "timestamp":"2026-11-09T12:30:05.123Z" }
--               }
--
--               Failure (4xx / 5xx):
--               {
--                 "success": false, "status": 403, "message": "...",
--                 "data": null,
--                 "error": { "code":"OUTSIDE_DUTY_LOCATION", "field":"checkoutlocation" },
--                 "meta": { "traceId":"<guid>", "timestamp":"..." }
--               }
--
-- HTTP status codes used:
--   200 OK                     Check-out recorded
--   400 Bad Request            A required parameter is missing
--   401 Unauthorized           Session token invalid / expired
--   403 Forbidden              Session not permitted, guard inactive, outside geofence
--   404 Not Found              No duty today / no open attendance record
--   409 Conflict               Duty state does not allow check-out (not started,
--                              already checked out, inactive shift, gate not configured)
--   422 Unprocessable Entity   Parameter present but malformed (IP, location)
--   500 Internal Server Error  Unexpected failure (logged to Niv_Error_Log)
--
-- Change log:
--   2026-11-09  Venkata Ramana
--     1. Wrapped the procedure in TRY/CATCH with SET XACT_ABORT ON; the
--        check-out is one explicit BEGIN/COMMIT TRANSACTION.
--     2. Unexpected errors are written to Niv_Error_Log (trace_id, procedure_name,
--        error_number, error_message, error_line, created_on) and the caller
--        gets a generic 500 with the trace id (no internal details leaked).
--     3. BUG: the procedure never returned a result. It now always returns a
--        standard JSON envelope (success / status / message / data / error / meta).
--     4. BUG: removed the leftover template line
--        "SELECT <@Param1, sysname, @p1>, <@Param2, sysname, @p2>" (syntax error).
--     5. BUG: removed WITH (NOLOCK) from the session, duty and attendance reads.
--        Dirty reads could let a check-out pass on uncommitted data. The guarded
--        UPDATEs (status = 'IN') still protect against double check-out.
--     6. BUG: duty lookup picked the lowest id for the day, so a guard with two
--        duties could be blocked by a COMPLETED one. A duty with status 'IN'
--        is now preferred.
--     7. HTTP codes aligned: invalid shift and gate-not-configured changed from
--        422 to 409 (state conflict, not a malformed request).
--     8. Corrected spelling in comments and messages; fixed indentation; added
--        missing Step 1 (input normalisation) and renumbered the steps.
--     9. CREATE PROCEDURE changed to CREATE OR ALTER dbo.USP_Guard_Clockout_Web.
--
-- Known issues / follow-ups (not changed here - need schema or owner decisions):
--   A. @dinfo and @ipadd are validated but never stored. Add check_out_ip and
--      check_out_device_info columns to Niv_Guard_Attendance and uncomment the
--      two lines in Step 9.
--   B. The session identifies a vendor, not a guard. Step 5 takes the first
--      active guard of that vendor/society. If a vendor has several guards,
--      this can check out the wrong one. dbo.fn_ValidateVendorSession should
--      return the staff id.
--   C. The passphrase is hard-coded. Move it to a secure store / config table.
--   D. Night shifts that cross midnight are not covered: only duties dated
--      today are searched.
--   E. Table/column names "Roaster" should read "Roster" (Niv_Duty_Roaster_Guard,
--      roaster_id). Left unchanged because renaming breaks dependent objects.
--
-- BCNF / normalisation notes (schema level - a procedure cannot enforce these):
--   - Niv_Gate_Details.location holds JSON ({"lat","long"}): not atomic (1NF).
--     Recommended: gate_latitude DECIMAL(9,6), gate_longitude DECIMAL(9,6)
--     (or one geography column) so no parsing is needed.
--   - Niv_Guard_Attendance.check_out_location is free text. Recommended:
--     check_out_latitude / check_out_longitude DECIMAL(9,6).
--   - Niv_Guard_Attendance.check_out_time is VARCHAR(8). Recommended:
--     DATETIME2 (the date part is otherwise lost at midnight boundaries).
--   - status exists on both Niv_Duty_Roaster_Guard and Niv_Guard_Attendance
--     (redundant, must be kept in sync). Prefer one source of truth, with the
--     other derived.
--   - Roster lookups by (staff_id, soc_id, duty_date) should be backed by a
--     unique constraint so there is a single determinant per duty.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Guard_Clockout_Web]
    @guardtoken        VARCHAR(MAX),
    @ipadd             VARCHAR(100),
    @dinfo             VARCHAR(100),
    @checkoutlocation  NVARCHAR(MAX)
AS
BEGIN
    -- NOCOUNT: suppress "rows affected" messages so they cannot interfere with the result set.
    SET NOCOUNT ON;
    -- XACT_ABORT: any run-time error doomes the transaction, so CATCH can always roll back cleanly.
    SET XACT_ABORT ON;
    ---------------------------------------------------------------------------
    -- Constants
    ---------------------------------------------------------------------------
    DECLARE @PassPhrase        VARCHAR(100) = 'KTS';   -- Passphrase used to decrypt stored session tokens (see follow-up C)
    DECLARE @MaxDistanceMeters INT          = 50;      -- Max distance (metres) between guard and gate for check-out
    ---------------------------------------------------------------------------
    -- Response / tracing
    -- @HttpStatus = NULL means "no outcome yet": every step runs only while it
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
    DECLARE @CheckLat         DECIMAL(9,6)  = NULL;   -- Guard latitude
    DECLARE @CheckLng         DECIMAL(9,6)  = NULL;   -- Guard longitude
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
        -- Step 1: Normalise input (trim; NULL becomes empty string)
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
                            -- Compressed form: validate the text on either side of "::".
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
        -- Step 4: Parse and validate the guard's check-out location (422)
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
        -- Step 5: Validate the guard session (401 / 403)
        -- dbo.fn_ValidateVendorSession always returns exactly one row.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT @VendorId     = v.VendorId,
                   @SocietyId    = v.SocId,
                   @FnErrorCode  = v.ErrorCode,
                   @FnErrorMsg   = v.ErrorMsg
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
        -- One query checks that the vendor contract is active AND that an
        -- active guard (staff_type = 'G') exists for this vendor and society.
        -- See follow-up B: the session does not identify the individual guard.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT TOP (1)
                   @StaffId = sd.staff_id
            FROM   Niv_Staff_Details AS sd
            INNER JOIN Niv_Vendor    AS v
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
        -- Step 7: Find today's duty roster entry and check it can be checked out
        -- The only valid status for check-out is 'IN' (checked in, not yet
        -- checked out). A duty in 'IN' status is preferred when the guard has
        -- more than one duty today.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT TOP (1)
                   @DutyId        = rg.id,
                   @GateId        = ISNULL(rg.gate_id, 0),
                   @DutyStatus    = rg.status,
                   @ShiftIsActive = CASE WHEN sm.shift_id IS NULL THEN 0 ELSE 1 END
            FROM   Niv_Duty_Roaster_Guard AS rg
            LEFT JOIN Niv_Shift_Master    AS sm
                   ON  sm.shift_id   = rg.shift_id
                  AND  sm.society_id = rg.soc_id
                  AND  sm.status     = 'A'
            WHERE  rg.staff_id  = @StaffId
              AND  rg.soc_id    = @SocietyId
              AND  rg.duty_date >= @Today
              AND  rg.duty_date <  DATEADD(DAY, 1, @Today)
            ORDER BY CASE WHEN rg.status = 'IN' THEN 0 ELSE 1 END,
                     rg.id;
            IF @DutyId = 0
            BEGIN
                SET @HttpStatus = 404;
                SET @ErrorCode  = 'DUTY_NOT_FOUND';
                SET @Message    = N'No duty is assigned to you for today.';
            END
            ELSE IF @ShiftIsActive = 0
            BEGIN
                SET @HttpStatus = 409;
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
        -- Step 8: Geofence - the guard must be within @MaxDistanceMeters of the gate
        -- Gate location is JSON {"lat":..,"long":..}. A missing gate, or a legacy
        -- plain-text location, fails the request (409) instead of skipping the
        -- check, so the radius rule can never be bypassed.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT TOP (1)
                   @GateLocationJson = gd.location
            FROM   Niv_Gate_Details AS gd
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
                SET @HttpStatus = 409;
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
        -- Step 9: Find the open attendance record for this duty (404)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT TOP (1)
                   @AttendanceId = ga.staff_attendance_id
            FROM   Niv_Guard_Attendance AS ga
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
        -- Step 10: Record the check-out (single transaction)
        -- The roster row is flipped IN -> COMPLETED first. If another request got
        -- there first, @@ROWCOUNT is 0 and nothing else is changed, so a double
        -- tap cannot close the attendance twice. Both updates commit together
        -- or not at all.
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
                -- Another request already closed the duty: nothing to undo, release the transaction.
                ROLLBACK TRANSACTION;
                SET @HttpStatus = 409;
                SET @ErrorCode  = 'ALREADY_CHECKED_OUT';
                SET @Message    = N'You have already checked out of this shift.';
            END
            ELSE
            BEGIN
                UPDATE Niv_Guard_Attendance WITH (ROWLOCK)
                SET    check_out_time     = @CheckOutTimeText,
                       check_out_location = @checkoutlocation,
                       -- check_out_ip          = @ipadd,   -- follow-up A: enable once the columns exist
                       -- check_out_device_info = @dinfo,
                       status             = 'COMPLETED'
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
        -- Step 11: Success data (200 OK)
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
        ---------------------------------------------------------------------------
        -- Unexpected error: roll back anything still open, log it, return 500.
        ---------------------------------------------------------------------------
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        -- Logging must never hide the original error, so it has its own TRY/CATCH.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@TraceId, @ProcName,      @ErrNumber,  @ErrMessage,   @ErrLine,   GETDATE());
        END TRY
        BEGIN CATCH
            -- Nothing more can be done if the log table itself fails; the 500 is still returned.
            SET @ErrNumber = @ErrNumber;
        END CATCH
        SET @HttpStatus = 500;
        SET @ErrorCode  = 'INTERNAL_ERROR';
        SET @ErrorField = NULL;
        SET @DataJson   = NULL;
        -- Internal details are never returned to the caller; the trace id links to Niv_Error_Log.
        SET @Message    = N'An unexpected error occurred. Please try again or contact support. Reference: '
                        + CONVERT(NVARCHAR(36), @TraceId);
    END CATCH
    ---------------------------------------------------------------------------
    -- Build the response envelope (runs for every outcome)
    ---------------------------------------------------------------------------
    IF @HttpStatus >= 400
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
               CONVERT(VARCHAR(30), SYSUTCDATETIME(), 126) + 'Z'                        AS [meta.timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    -- The API layer maps http_status to the HTTP response code and returns response_json as the body.
    SELECT @HttpStatus   AS http_status,
           @ResponseJson AS response_json;
END
GO
