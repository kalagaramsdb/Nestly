/****** Object:  StoredProcedure [dbo].[USP_Admin_Guard_Duty_Roster]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
/* =============================================================================
   Author       : Venkata Ramana
   Created by   : Venkata Ramana
   Create date  : 2026-10-29
   Modified by  : Venkata Ramana
   Modified date: 2026-11-01
   Procedure    : dbo.USP_Admin_Guard_Duty_Roster
   Description  :
       Generates the guard duty roster for one society for a given number of
       weeks and returns the generated roster as a JSON document.
       Rotation rules
         1. Only active guards (staff_type = 'G', status = 'A') are rostered.
         2. A guard's SHIFT changes every 2 weeks (shift 1 -> 2 -> 3 -> 1 ...).
         3. A guard's GATE changes every week (gate 1 -> 2 -> 3 -> 1 ...).
         4. Guards in the same shift start on different gates, so two guards
            in one shift do not share a gate (unless guards > gates).
         5. Guards are rostered only between joining_date and exit_date.
         6. Guards supplied by a vendor are rostered only when the vendor's
            contract_status is 'A' (active). Any other status, such as 'P',
            gets no duty. Guards with no vendor (own staff) are always
            eligible.
       Processing steps
         Step 1  Input validation                          -> 400
         Step 2  Admin session validation                  -> 401
         Step 3  Role / permission authorization           -> 403
         Step 4  Society lookup from Niv_Admin_Users        -> 403
         Step 5  Master data check (shifts, gates, guards) -> 422
         Step 6  Generate roster inside ONE transaction    -> 409 (conflict)
                 (delete old rows if @overwrite = 1, insert, write audit log)
         Step 7  Build the JSON response
         On any unexpected error: rollback, write to Niv_Error_Log, return 500.
   Parameters   :
       @session_token  Admin session token (required)
       @ipadd          Client IP address, max 45 characters (required)
       @dinfo          Device / user-agent information (required)
       @start_date     First day of the roster, must be a MONDAY (required)
       (The society is NOT an input. It is read from Niv_Admin_Users using
        the admin of the session token.)
       @no_of_weeks    Number of weeks, 1 to 52 (default 4)
       @overwrite      1 = replace existing roster rows in the date range
                       0 = return 409 if roster rows already exist (default)
   Returns      :
       One row, one column ("response") containing a JSON document:
       {
         "statusCode": 200,
         "success": true,
         "message": "Roster generated successfully.",
         "data": {
           "societyId": 1, "startDate": "2026-11-02", "endDate": "2026-11-29",
           "noOfWeeks": 4, "rowsDeleted": 0, "rowsInserted": 140,
           "roster": [ { "dutyDate": "2026-11-02", "dayName": "Monday",
                         "weekNo": 1, "staffId": 11, "employeeCode": "G001",
                         "shiftId": 1, "shiftName": "Morning",
                         "startTime": "06:00", "endTime": "14:00",
                         "gateId": 1, "gateName": "Main Gate",
                         "status": "ASSIGNED" } ]
         },
         "error": null,
         "traceId": "5F0C...",
         "timestamp": "2026-10-29T10:15:30.1234567"
       }
       Error example:
       { "statusCode": 403, "success": false, "message": "...", "data": null,
         "error": { "code": "FORBIDDEN" }, "traceId": "...", "timestamp": "..." }
   HTTP status codes used:
       200 OK                    Roster generated
       400 Bad Request           Missing / invalid input
       401 Unauthorized          Invalid or expired session
       403 Forbidden             No permission / society not allowed
       409 Conflict              Roster already exists (@overwrite = 0) or
                                 another generation is already running
       422 Unprocessable Entity  No active shifts / gates / guards
       500 Internal Server Error Unexpected failure (see traceId in error log)
   Normalization notes (BCNF) :
       * Niv_Duty_Roaster_Guard stores only keys (staff_id, shift_id, gate_id).
         Names and times are NOT copied into it; they are read by joins from
         Niv_Staff_Details, Niv_Shift_Master and Niv_Gate_Details, so no
         attribute is stored twice.
       * Candidate key of the roster: (soc_id, staff_id, duty_date). Recommended:
           CREATE UNIQUE INDEX UX_Niv_Duty_Roaster_Guard_Day
               ON dbo.Niv_Duty_Roaster_Guard (soc_id, staff_id, duty_date);
         (duty_date is DATETIME; store the date part only, or change it to DATE.)
       * assigned_zone depends on the gate, not on the roster row. Keep it on
         Niv_Gate_Details (it already has "location") and drop it from the
         roster table. This procedure leaves it NULL.
       * Status text (A / Active / ASSIGNED) should come from lookup tables or
         one agreed value per table. Gate status is matched as 'A' or 'Active'
         until the data is cleaned.
   Change log   :
       Date        Author           Description
       ----------  ---------------  ------------------------------------------
       2026-10-29  Venkata Ramana   Initial version.
       2026-10-29  Venkata Ramana   Fixes and improvements:
                                    - Renamed "Roaster" to "Roster" in the
                                      procedure name (table names unchanged).
                                    - Removed the template line
                                      SELECT <@Param1, sysname, @p1> that
                                      stopped the procedure compiling.
                                    - Added TRY/CATCH, XACT_ABORT, one
                                      transaction (BEGIN / COMMIT / ROLLBACK).
                                    - Row count is now read immediately after
                                      each DELETE / INSERT (it was 0 after
                                      COMMIT).
                                    - Date filters are now range based
                                      (sargable) instead of CAST on the column.
                                    - Existing roster rows now return 409
                                      instead of being skipped silently.
                                    - Added application lock so two admins
                                      cannot generate the same society at once.
                                    - Removed NOLOCK (dirty reads can give a
                                      wrong roster); reads are READ COMMITTED.
                                    - Plain HTTP status codes, JSON envelope
                                      response, trace id on every response.
                                    - Audit log on success, error log on failure.
       2026-10-29  Venkata Ramana   Society id is no longer an input parameter;
                                    it is read from Niv_Admin_Users for the
                                    session's admin (active admins only).
                                    Removed the super admin override.
       2026-11-01  Venkata Ramana   Vendor contract status rule: only guards of
                                    a vendor with contract_status 'A' are
                                    rostered (Step 5 count and Step 6b Guards
                                    CTE). Allowed values are kept in
                                    @AllowedContractStatus.
   ============================================================================= */
CREATE   PROCEDURE [dbo].[USP_Admin_Guard_Duty_Roster]
    @session_token  VARCHAR(MAX),
    @ipadd          VARCHAR(100),
    @dinfo          VARCHAR(100),
    @start_date     DATE   = NULL,
    @no_of_weeks    INT    = 4,
    @overwrite      BIT    = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;      -- any run-time error doomes the transaction; CATCH rolls it back
    ---------------------------------------------------------------------
    -- Response state
    ---------------------------------------------------------------------
    DECLARE @StatusCode     INT              = 200;
    DECLARE @Message        NVARCHAR(500)    = N'Roster generated successfully.';
    DECLARE @ErrorCode      NVARCHAR(50)     = NULL;              -- machine-readable error code
    DECLARE @TraceId        UNIQUEIDENTIFIER = NEWID();           -- returned on every response
    DECLARE @DataJson       NVARCHAR(MAX)    = NULL;
    DECLARE @ErrorJson      NVARCHAR(MAX)    = NULL;
    DECLARE @RosterJson     NVARCHAR(MAX)    = NULL;
    DECLARE @Response       NVARCHAR(MAX)    = NULL;
    ---------------------------------------------------------------------
    -- Session and authorization state
    ---------------------------------------------------------------------
    DECLARE @PassPhrase     VARCHAR(100)     = 'KTS';             -- TODO: move to secure storage
    DECLARE @CurrentDate    DATETIME         = GETDATE();         -- GETDATE() is not allowed inside
                                                                  -- fn_ValidateAdminSession
    DECLARE @AdminId        BIGINT           = NULL;
    DECLARE @RoleId         BIGINT           = NULL;
    DECLARE @SocietyId      BIGINT           = NULL;
    DECLARE @FnErrorCode    INT              = NULL;
    DECLARE @FnErrorMsg     VARCHAR(500)     = NULL;
    ---------------------------------------------------------------------
    -- Error details (filled in the CATCH block)
    ---------------------------------------------------------------------
    DECLARE @ErrNumber      INT              = NULL;
    DECLARE @ErrMessage     NVARCHAR(4000)   = NULL;
    DECLARE @ErrLine        INT              = NULL;
    DECLARE @ProcName       NVARCHAR(400)    =
            QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    ---------------------------------------------------------------------
    -- Working variables and constants
    ---------------------------------------------------------------------
    DECLARE @EndDate        DATE             = NULL;
    DECLARE @ShiftCount     INT              = 0;
    DECLARE @GateCount      INT              = 0;
    DECLARE @GuardCount     INT              = 0;
    DECLARE @RowsDeleted    INT              = 0;
    DECLARE @RowsInserted   INT              = 0;
    DECLARE @LockResult     INT              = 0;
    DECLARE @LockName       NVARCHAR(255)    = NULL;
    DECLARE @NewValueJson   NVARCHAR(MAX)    = NULL;
    DECLARE @DutyStatus     VARCHAR(20)      = 'ASSIGNED';        -- status written to the roster
    DECLARE @ModuleName     VARCHAR(100)     = 'Guard Duty Roster';
    -- Permissions that allow generating the roster (ANY of these).
    -- TODO: replace with the roster-specific (write) permission ids.
    DECLARE @RequiredPermission TABLE (permission_id BIGINT NOT NULL PRIMARY KEY);
    INSERT INTO @RequiredPermission (permission_id)
    VALUES (89), (90), (91), (92);
    -- Vendor contract statuses whose guards can be given duty.
    -- Only 'A' (active); any other status gets no duty. Change here only.
    DECLARE @AllowedContractStatus TABLE (contract_status VARCHAR(5) NOT NULL PRIMARY KEY);
    INSERT INTO @AllowedContractStatus (contract_status)
    VALUES ('A');
    BEGIN TRY
        -----------------------------------------------------------------
        -- Step 1: Input validation
        -----------------------------------------------------------------
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        SET @no_of_weeks   = ISNULL(@no_of_weeks, 4);
        SET @overwrite     = ISNULL(@overwrite, 0);
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Session token is required.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'IP address is required.';
        END
        ELSE IF LEN(@ipadd) > 45                    -- audit column ip_address is VARCHAR(45)
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'IP address is invalid.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Device information is required.';
        END
        ELSE IF @start_date IS NULL
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Start date is required.';
        END
        ELSE IF DATEDIFF(DAY, '19000101', @start_date) % 7 <> 0     -- 1900-01-01 was a Monday;
        BEGIN                                                       -- independent of SET DATEFIRST
            SET @StatusCode = 400;
            SET @Message    = N'Start date must be a Monday.';
        END
        ELSE IF @no_of_weeks < 1 OR @no_of_weeks > 52
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Number of weeks must be between 1 and 52.';
        END
        -----------------------------------------------------------------
        -- Step 2: Validate the admin session
        -----------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @AdminId     = v.AdminUserId,
                   @RoleId      = v.RoleId,
                   @FnErrorCode = v.ErrorCode,
                   @FnErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDate) AS v;
            IF @@ROWCOUNT = 0 OR @FnErrorCode IS NULL
            BEGIN
                -- Function returned nothing: treat as an invalid session
                SET @StatusCode = 401;
                SET @Message    = N'Invalid or expired session.';
            END
            ELSE IF @FnErrorCode <> 200
            BEGIN
                -- Pass through the function's verdict, but never let an
                -- out-of-range value leak out as an HTTP code.
                SET @StatusCode = CASE WHEN @FnErrorCode BETWEEN 400 AND 599
                                       THEN @FnErrorCode
                                       ELSE 401
                                  END;
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
            END
        END
        -----------------------------------------------------------------
        -- Step 3: Authorize the role (ANY required permission is enough)
        -----------------------------------------------------------------
        IF @StatusCode = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Role_Permissions AS rp
                                  INNER JOIN @RequiredPermission AS rq
                                          ON rq.permission_id = rp.permission_id
                           WHERE  rp.role_id = @RoleId)
        BEGIN
            SET @StatusCode = 403;
            SET @Message    = N'You are not allowed to perform this operation.';
        END
        -----------------------------------------------------------------
        -- Step 4: Society lookup
        -- The society always comes from the admin who owns the session.
        -----------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SELECT @SocietyId = society_id
            FROM   dbo.Niv_Admin_Users WITH (NOLOCK)
            WHERE  admin_user_id = @AdminId
              AND  is_active     = 'A';
            IF @SocietyId IS NULL
            BEGIN
                SET @StatusCode = 403;
                SET @Message    = N'No active society is assigned to this admin.';
            END
        END
        -----------------------------------------------------------------
        -- Step 5: Master data check - shifts, gates and guards must exist
        -----------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SELECT @ShiftCount = COUNT(*)
            FROM   dbo.Niv_Shift_Master
            WHERE  society_id = @SocietyId
              AND  status     = 'A';
            SELECT @GateCount = COUNT(*)
            FROM   dbo.Niv_Gate_Details
            WHERE  soc_id = @SocietyId
              AND  status IN ('A', 'Active');
            -- Same eligibility rule as the Guards CTE in Step 6b
            SELECT @GuardCount = COUNT(*)
            FROM   dbo.Niv_Staff_Details AS sd
                   LEFT JOIN dbo.Niv_Vendor AS v
                          ON v.vendor_id = sd.vendor_id
            WHERE  sd.soc_id     = @SocietyId
              AND  sd.status     = 'A'
              AND  sd.staff_type = 'G'
              AND  (   sd.vendor_id IS NULL                       -- own staff, no vendor
                    OR EXISTS (SELECT 1
                               FROM   @AllowedContractStatus AS cs
                               WHERE  cs.contract_status = v.contract_status));
            IF @ShiftCount = 0
            BEGIN
                SET @StatusCode = 422;
                SET @Message    = N'No active shifts found for this society.';
            END
            ELSE IF @GateCount = 0
            BEGIN
                SET @StatusCode = 422;
                SET @Message    = N'No active gates found for this society.';
            END
            ELSE IF @GuardCount = 0
            BEGIN
                SET @StatusCode = 422;
                SET @Message    = N'No active guards found for this society.';
            END
        END
        -----------------------------------------------------------------
        -- Step 6: Generate the roster (single transaction)
        -----------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SET @EndDate = DATEADD(DAY, @no_of_weeks * 7 - 1, @start_date);
            BEGIN TRANSACTION;
            -- One generation per society at a time (released on COMMIT / ROLLBACK)
            SET @LockName = CONCAT(N'GuardRoster:', @SocietyId);
            EXEC @LockResult = sp_getapplock
                 @Resource    = @LockName,
                 @LockMode    = 'Exclusive',
                 @LockOwner   = 'Transaction',
                 @LockTimeout = 10000;
            IF @LockResult < 0
            BEGIN
                ROLLBACK TRANSACTION;
                SET @StatusCode = 409;
                SET @Message    = N'Another roster generation is in progress for this society. Please try again.';
            END
            ELSE IF @overwrite = 0
                AND EXISTS (SELECT 1
                            FROM   dbo.Niv_Duty_Roaster_Guard
                            WHERE  soc_id    = @SocietyId
                              AND  duty_date >= @start_date
                              AND  duty_date <  DATEADD(DAY, 1, @EndDate))
            BEGIN
                ROLLBACK TRANSACTION;
                SET @StatusCode = 409;
                SET @Message    = N'A roster already exists for this date range. Use overwrite to replace it.';
            END
            ELSE
            BEGIN
                -- 6a. Remove the existing roster for the range (overwrite only)
                IF @overwrite = 1
                BEGIN
                    DELETE FROM dbo.Niv_Duty_Roaster_Guard
                    WHERE  soc_id    = @SocietyId
                      AND  duty_date >= @start_date
                      AND  duty_date <  DATEADD(DAY, 1, @EndDate);
                    SET @RowsDeleted = @@ROWCOUNT;
                END
                -- 6b. Insert the new roster
                --     Guards   : numbered 0..n-1 by staff_id
                --                (vendor guards only if contract_status = 'A')
                --     Shifts   : numbered 0..n-1 by start_time
                --     Gates    : numbered 0..n-1 by gate_id
                --     shift_idx: (guard_no + completed 2-week blocks) % shift count
                --     gate_idx : (guard_no / shift count + completed weeks) % gate count
                ;WITH Days AS
                (
                    SELECT 0 AS n
                    UNION ALL
                    SELECT n + 1 FROM Days WHERE n < @no_of_weeks * 7 - 1
                ),
                Guards AS
                (
                    SELECT sd.staff_id,
                           sd.joining_date,
                           sd.exit_date,
                           ROW_NUMBER() OVER (ORDER BY sd.staff_id) - 1 AS guard_no
                    FROM   dbo.Niv_Staff_Details AS sd
                           LEFT JOIN dbo.Niv_Vendor AS v
                                  ON v.vendor_id = sd.vendor_id
                    WHERE  sd.soc_id     = @SocietyId
                      AND  sd.status     = 'A'
                      AND  sd.staff_type = 'G'
                      AND  (   sd.vendor_id IS NULL
                            OR EXISTS (SELECT 1
                                       FROM   @AllowedContractStatus AS cs
                                       WHERE  cs.contract_status = v.contract_status))
                ),
                Shifts AS
                (
                    SELECT shift_id,
                           ROW_NUMBER() OVER (ORDER BY start_time, shift_id) - 1 AS shift_no
                    FROM   dbo.Niv_Shift_Master
                    WHERE  society_id = @SocietyId
                      AND  status     = 'A'
                ),
                Gates AS
                (
                    SELECT gate_id,
                           ROW_NUMBER() OVER (ORDER BY gate_id) - 1 AS gate_no
                    FROM   dbo.Niv_Gate_Details
                    WHERE  soc_id = @SocietyId
                      AND  status IN ('A', 'Active')
                ),
                Plan_ AS
                (
                    SELECT gd.staff_id,
                           DATEADD(DAY, d.n, @start_date)                                  AS duty_date,
                           (gd.guard_no + (d.n / 7) / 2) % @ShiftCount                     AS shift_idx,  -- shift changes every 2 weeks
                           ((gd.guard_no / @ShiftCount) + (d.n / 7)) % @GateCount          AS gate_idx,   -- gate changes every week
                           gd.joining_date,
                           gd.exit_date
                    FROM   Days AS d
                           CROSS JOIN Guards AS gd
                )
                INSERT INTO dbo.Niv_Duty_Roaster_Guard
                       (soc_id, staff_id, shift_id, gate_id, duty_date, status, assigned_zone)
                SELECT @SocietyId,
                       p.staff_id,
                       sh.shift_id,
                       gt.gate_id,
                       p.duty_date,
                       @DutyStatus,
                       NULL
                FROM   Plan_ AS p
                       INNER JOIN Shifts AS sh ON sh.shift_no = p.shift_idx
                       INNER JOIN Gates  AS gt ON gt.gate_no  = p.gate_idx
                WHERE  (p.joining_date IS NULL OR p.joining_date <= p.duty_date)
                  AND  (p.exit_date    IS NULL OR p.exit_date    >  p.duty_date)
                OPTION (MAXRECURSION 400);                  -- 52 weeks = 364 days
                SET @RowsInserted = @@ROWCOUNT;             -- read immediately after the INSERT
                -- 6c. Audit log (status 200 only)
                SET @NewValueJson =
                (
                    SELECT @SocietyId    AS societyId,
                           @start_date   AS startDate,
                           @EndDate      AS endDate,
                           @no_of_weeks  AS noOfWeeks,
                           @overwrite    AS overwrite,
                           @RowsDeleted  AS rowsDeleted,
                           @RowsInserted AS rowsInserted
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                );
                INSERT INTO dbo.Niv_Admin_Audit_Logs
                       (admin_user_id, society_id, action, module_name, entity_type,
                        entity_id, old_value_json, new_value_json, ip_address,
                        user_agent, created_at)
                VALUES (@AdminId, @SocietyId, 'GENERATE', @ModuleName, 'Niv_Duty_Roaster_Guard',
                        NULL, NULL, @NewValueJson, @ipadd,
                        @dinfo, @CurrentDate);
                COMMIT TRANSACTION;
                SET @Message = CONCAT(N'Roster generated successfully. Rows inserted: ', @RowsInserted, N'.');
            END
        END
        -----------------------------------------------------------------
        -- Step 7: Read the generated roster for the response (success only)
        -----------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SET @RosterJson =
            (
                SELECT CONVERT(CHAR(10), r.duty_date, 23)                    AS dutyDate,
                       DATENAME(WEEKDAY, r.duty_date)                        AS dayName,
                       DATEDIFF(DAY, @start_date, r.duty_date) / 7 + 1       AS weekNo,
                       sd.staff_id as StaffID,
                       (select v.name from Niv_Staff_Details s, Niv_Vendor v with (nolock) where s.vendor_id = v.vendor_id and s.status = 'A' and s.staff_id = sd.staff_id)                                           AS staffName,
                       sd.employee_code                                      AS employeeCode,
                       sm.shift_id                                           AS shiftId,
                       sm.shift_name                                         AS shiftName,
                       CONVERT(CHAR(5), sm.start_time, 108)                  AS startTime,
                       CONVERT(CHAR(5), sm.end_time,   108)                  AS endTime,
                       --g.gate_id                                             AS gateId,
                       g.gate_name                                           AS gateName,
                       r.status                                              AS status
                FROM   dbo.Niv_Duty_Roaster_Guard AS r
                       INNER JOIN dbo.Niv_Staff_Details AS sd ON sd.staff_id = r.staff_id
                       INNER JOIN dbo.Niv_Shift_Master  AS sm ON sm.shift_id = r.shift_id
                       INNER JOIN dbo.Niv_Gate_Details  AS g  ON g.gate_id   = r.gate_id
                WHERE  r.soc_id    = @SocietyId
                  AND  r.duty_date >= @start_date
                  AND  r.duty_date <  DATEADD(DAY, 1, @EndDate)
                ORDER BY r.duty_date, sm.start_time, g.gate_name, sd.employee_code
                FOR JSON PATH
            );
            SET @DataJson =
            (
                SELECT @SocietyId                   AS societyId,
                       CONVERT(CHAR(10), @start_date, 23) AS startDate,
                       CONVERT(CHAR(10), @EndDate,    23) AS endDate,
                       @no_of_weeks                 AS noOfWeeks,
                       @RowsDeleted                 AS rowsDeleted,
                       @RowsInserted                AS rowsInserted,
                       JSON_QUERY(ISNULL(@RosterJson, N'[]')) AS roster
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
            );
        END
    END TRY
    BEGIN CATCH
        -----------------------------------------------------------------
        -- Unexpected error: roll back, log, return 500
        -----------------------------------------------------------------
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        SET @StatusCode = 500;
        SET @Message    = N'An unexpected error occurred. Please contact support with the trace id.';
        SET @DataJson   = NULL;
        -- Logging must never hide the original error, so it has its own TRY/CATCH
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@TraceId, @ProcName, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            SET @ErrNumber = NULL;      -- logging failed; the 500 response is still returned
        END CATCH
    END CATCH
    ---------------------------------------------------------------------
    -- Build the error object (non-2xx only)
    ---------------------------------------------------------------------
    IF @StatusCode <> 200
    BEGIN
        SET @ErrorCode = CASE @StatusCode
                             WHEN 400 THEN N'BAD_REQUEST'
                             WHEN 401 THEN N'UNAUTHORIZED'
                             WHEN 403 THEN N'FORBIDDEN'
                             WHEN 409 THEN N'CONFLICT'
                             WHEN 422 THEN N'UNPROCESSABLE_ENTITY'
                             WHEN 500 THEN N'INTERNAL_SERVER_ERROR'
                             ELSE N'ERROR'
                         END;
        SET @ErrorJson = (SELECT @ErrorCode AS code FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
    END
    ---------------------------------------------------------------------
    -- Final JSON response (single envelope for every outcome)
    ---------------------------------------------------------------------
    SET @Response =
    (
        SELECT @StatusCode                                        AS statusCode,
               CAST(CASE WHEN @StatusCode = 200 THEN 1 ELSE 0 END AS BIT) AS success,
               @Message                                           AS [message],
               JSON_QUERY(@DataJson)                              AS [data],
               JSON_QUERY(@ErrorJson)                             AS [error],
               @TraceId                                           AS traceId,
               CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127)        AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @Response AS response;
END
GO
