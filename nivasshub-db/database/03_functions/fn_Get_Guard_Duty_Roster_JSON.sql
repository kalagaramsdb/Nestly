/****** Object:  UserDefinedFunction [dbo].[fn_Get_Guard_Duty_Roster_JSON]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  2026-11-01
-- Modified by:  Venkata Ramana
-- Modified on:  2026-11-01
-- Description:  Returns the guard duty roster of a society as a JSON
--               document. Each row combines the assigned staff member,
--               their vendor, the shift timings and the gate details.
--
-- Parameters:
--     @society_id   BIGINT   Society identifier. Must be a positive number.
--
-- Returns:      NVARCHAR(MAX) - JSON envelope
--     {
--         "success"    : true | false,
--         "statusCode" : 200 | 400,
--         "message"    : "Human readable message",
--         "data"       : [ {
--                 "rosterId"       : bigint,
--                 "employeeCode"   : string,
--                 "staffType"      : string,
--                 "vendorName"     : string,
--                 "contractStatus" : string,   -- e.g. 'A' = Active, 'P' = Pending
--                 "dutyDate"       : "yyyy-MM-dd",
--                 "dutyStatus"     : string,   -- Niv_Duty_Roaster_Guard.status
--                 "assignedZone"   : string,
--                 "shiftId"        : bigint,
--                 "shiftName"      : string,
--                 "startTime"      : "HH:mm",
--                 "endTime"        : "HH:mm",
--                 "gateName"       : string,
--                 "gateType"       : string,
--                 "location"       : { "lat": decimal, "long": decimal }
--             } ],
--         "meta"       : { "societyId": bigint, "totalRecords": int,
--                          "timestamp": "yyyy-MM-ddTHH:mm:ssZ" (UTC) }
--     }
--
-- Usage:        SELECT dbo.fn_Get_Guard_Duty_Roster_JSON(33) AS result;
--
-- Dependencies: Niv_Duty_Roaster_Guard, Niv_Staff_Details, Niv_Vendor,
--               Niv_Shift_Master, Niv_Gate_Details
--               (table name "Roaster" is a legacy misspelling of "Roster";
--                kept as-is because renaming a table is a separate change)
--
-- Notes:        Niv_Staff_Details has no name column; the vendor name is
--               returned as vendorName. Vendor phone (varbinary) is
--               intentionally not exposed.
--               Niv_Gate_Details.location stores JSON, for example
--               {"lat":17.385044,"long":78.486671}.
--
-- Change log:
-- ---------------------------------------------------------------------
-- Date        | Author          | Description
-- ---------------------------------------------------------------------
-- 2026-11-01  | Venkata Ramana  | Initial version: combined 4 separate
--             |                 | queries into one JSON function.
-- 2026-11-01  | Venkata Ramana  | Flat array output with nested location.
-- 2026-11-01  | Venkata Ramana  | Response wrapped in standard envelope;
--             |                 | input validation added; join and
--             |                 | filter bugs fixed; spelling corrected.
-- 2026-11-01  | Venkata Ramana  | Aligned with actual schema (status,
--             |                 | employeeCode, staffType, assignedZone).
-- 2026-11-01  | Venkata Ramana  | Fixed location returning null: the
--             |                 | column holds JSON, so lat/long are now
--             |                 | read with JSON_VALUE instead of being
--             |                 | split at a comma. Removed OUTER APPLY.
-- ---------------------------------------------------------------------
-- =============================================
CREATE   FUNCTION [dbo].[fn_Get_Guard_Duty_Roster_JSON]
(
    @society_id BIGINT
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    -- -----------------------------------------------------------------
    -- Variable declarations
    -- -----------------------------------------------------------------
    DECLARE @data          NVARCHAR(MAX);   -- Roster rows as a JSON array
    DECLARE @total_records INT;             -- Number of rows returned
    DECLARE @timestamp_utc VARCHAR(20);     -- ISO 8601 UTC timestamp
    SET @timestamp_utc = CONVERT(VARCHAR(19), SYSUTCDATETIME(), 126) + 'Z';
    -- -----------------------------------------------------------------
    -- Step 1: Validate input.
    -- -----------------------------------------------------------------
    IF @society_id IS NULL OR @society_id <= 0
    BEGIN
        RETURN
        (
            SELECT
                CAST(0 AS BIT)                          AS success,
                400                                     AS statusCode,
                'Invalid society id'                    AS message,
                JSON_QUERY('[]')                        AS data,
                @society_id                             AS [meta.societyId],
                0                                       AS [meta.totalRecords],
                @timestamp_utc                          AS [meta.timestamp]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END;
    -- -----------------------------------------------------------------
    -- Step 2: Build the roster array.
    -- -----------------------------------------------------------------
    SET @data =
    (
        SELECT
            -- Roster key
            r.id                                        AS rosterId,
            -- Staff / vendor (who)
            s.employee_code                             AS employeeCode,
            s.staff_type                                AS staffType,
            v.name                                      AS vendorName,
            v.contract_status                           AS contractStatus,
            -- Roster (when, status, zone)
            CONVERT(VARCHAR(10), r.duty_date, 23)       AS dutyDate,     -- yyyy-MM-dd
            r.status                                    AS dutyStatus,
            r.assigned_zone                             AS assignedZone,
            -- Shift (timings)
            sm.shift_id                                 AS shiftId,
            sm.shift_name                               AS shiftName,
            CONVERT(VARCHAR(5), sm.start_time, 108)     AS startTime,    -- HH:mm
            CONVERT(VARCHAR(5), sm.end_time, 108)       AS endTime,      -- HH:mm
            -- Gate (where). "location" is stored as JSON text, e.g.
            -- {"lat":17.385044,"long":78.486671}. The dotted aliases build
            -- the nested "location" object. Invalid or missing JSON gives
            -- null instead of failing.
            g.gate_name                                 AS gateName,
            g.gate_type                                 AS gateType,
            CASE WHEN ISJSON(g.location) = 1
                 THEN TRY_CAST(JSON_VALUE(g.location, '$.lat') AS DECIMAL(9, 6))
            END                                         AS [location.lat],
            CASE WHEN ISJSON(g.location) = 1
                 THEN TRY_CAST(JSON_VALUE(g.location, '$.long') AS DECIMAL(9, 6))
            END                                         AS [location.long]
        FROM Niv_Duty_Roaster_Guard AS r WITH (NOLOCK)
        -- Staff must exist, be active and belong to the society.
        INNER JOIN Niv_Staff_Details AS s WITH (NOLOCK)
                ON s.staff_id = r.staff_id
               AND s.soc_id   = @society_id
               AND s.status   = 'A'
        -- Vendor must belong to the requested society (tenant isolation).
        INNER JOIN Niv_Vendor AS v WITH (NOLOCK)
                ON v.vendor_id  = s.vendor_id
               AND v.society_id = @society_id
        -- LEFT JOIN: a duty must not silently disappear because its
        -- shift or gate was later deactivated. Fields come back as null.
        LEFT JOIN Niv_Shift_Master AS sm WITH (NOLOCK)
               ON sm.shift_id   = r.shift_id
              AND sm.society_id = @society_id
              AND sm.status     = 'A'
        LEFT JOIN Niv_Gate_Details AS g WITH (NOLOCK)
               ON g.gate_id = r.gate_id
              AND g.soc_id  = @society_id
              AND g.status  = 'A'
        WHERE r.soc_id = @society_id
        ORDER BY r.duty_date, sm.start_time, r.id
        FOR JSON PATH, INCLUDE_NULL_VALUES
    );
    -- No rows: return an empty array, never NULL.
    SET @data = ISNULL(@data, '[]');
    SELECT @total_records = COUNT(*) FROM OPENJSON(@data);
    -- -----------------------------------------------------------------
    -- Step 3: Return the standard response envelope.
    -- -----------------------------------------------------------------
    RETURN
    (
        SELECT
            CAST(1 AS BIT)                              AS success,
            200                                         AS statusCode,
            CASE WHEN @total_records = 0
                 THEN 'No duty roster records found'
                 ELSE 'Duty roster fetched successfully'
            END                                         AS message,
            JSON_QUERY(@data)                           AS data,
            @society_id                                 AS [meta.societyId],
            @total_records                              AS [meta.totalRecords],
            @timestamp_utc                              AS [meta.timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
END
GO
