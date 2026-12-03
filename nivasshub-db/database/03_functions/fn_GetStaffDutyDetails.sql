/****** Object:  UserDefinedFunction [dbo].[fn_GetStaffDutyDetails]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:        Venkata Ramana
-- Created By:    Venkata Ramana
-- Create Date:   01-Nov-2026
-- Modified By:   Venkata Ramana
-- Modified Date: 01-Nov-2026
-- Description:   Returns the duty roster details of a security guard (staff member)
--                as a single flat JSON array. Each element is one duty date with
--                its shift, gate and vendor details.
--
-- Parameters:    @StaffId  INT  - Staff identifier (Niv_Staff_Details.staff_id)
--
-- Returns:       NVARCHAR(MAX) - JSON array, ordered by duty date ascending:
--                [
--                  {
--                    "staffId", "vendorId", "vendorName", "contractStatus",
--                    "socId", "dutyDate", "dutyStatus",
--                    "shiftId", "shiftName", "startTime", "endTime",
--                    "gateId", "gateName", "gateType",
--                    "location": { "lat": 0, "long": 0 }
--                  }
--                ]
--                Returns [] when the staff id is invalid, the staff is not
--                active, or no duties exist.
--                "location" is returned as a JSON object when the gate's
--                location is valid JSON, otherwise null.
--
-- Tables Used:   Niv_Duty_Roaster_Guard, Niv_Shift_Master, Niv_Gate_Details,
--                Niv_Staff_Details, Niv_Vendor
--
-- Usage:         SELECT dbo.fn_GetStaffDutyDetails(39) AS DutyDetailsJson;
--
-- Requires:      SQL Server 2016 SP1 or later (CREATE OR ALTER, FOR JSON, JSON_QUERY)
--
-- Change Log
-- ---------------------------------------------------------------------------
-- Date         Modified By      Description
-- ---------------------------------------------------------------------------
-- 01-Nov-2026  Venkata Ramana   Initial version.
--                               - Merged five queries into one JSON function.
--                               - Fixed spelling in function name.
--                               - Removed hardcoded society id (33).
--                               - Removed NOLOCK hints (dirty reads).
--                               - Normalized response (staff/shifts/gates/duties).
-- 01-Nov-2026  Venkata Ramana   Changed response to a single flat JSON array.
--                               - One element per duty date.
--                               - Removed the success/message envelope.
--                               - Invalid input or no data returns [].
-- 01-Nov-2026  Venkata Ramana   Fixed escaped location string.
--                               - Wrapped g.location in JSON_QUERY so lat/long
--                                 is returned as a JSON object.
--                               - ISJSON check returns null for non-JSON text
--                                 so the output stays valid.
-- 01-Nov-2026  Venkata Ramana   Fixed vendorName returning null.
--                               - Vendor 51 has contract_status = 'P', which the
--                                 contract_status = 'A' join filter excluded.
--                               - Removed the filter from the Niv_Vendor join.
--                               - Added contractStatus to the output.
-- ---------------------------------------------------------------------------
-- =============================================
CREATE   FUNCTION [dbo].[fn_GetStaffDutyDetails]
(
    @StaffId INT
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    ---------------------------------------------------------------------------
    -- Variable declarations
    ---------------------------------------------------------------------------
    DECLARE @Result NVARCHAR(MAX);
    ---------------------------------------------------------------------------
    -- Step 1: Validate input
    ---------------------------------------------------------------------------
    IF @StaffId IS NULL OR @StaffId <= 0
    BEGIN
        RETURN N'[]';
    END;
    ---------------------------------------------------------------------------
    -- Step 2: Build the flat duty array
    --         INNER JOIN on staff     : only active staff are returned.
    --         LEFT JOIN on others     : a duty row is kept even when its shift,
    --                                   gate or vendor record is inactive or missing.
    --         vendor                  : not filtered by contract_status, so the name
    --                                   is returned for any contract state. The
    --                                   status is exposed as contractStatus.
    --         location                : stored as JSON text, so JSON_QUERY embeds it
    --                                   as an object instead of an escaped string.
    ---------------------------------------------------------------------------
    SET @Result =
    (
        SELECT
           -- r.staff_id                            AS [staffId],
            --sd.vendor_id                          AS [vendorId],
            v.name                                AS [vendorName],
            v.contract_status                     AS [contractStatus],
            --r.soc_id                              AS [socId],
            CONVERT(CHAR(10), r.duty_date, 23)    AS [dutyDate],     -- yyyy-MM-dd (ISO 8601)
            r.status                              AS [dutyStatus],
            r.shift_id                            AS [shiftId],
            s.shift_name                          AS [shiftName],
            CONVERT(CHAR(5), s.start_time, 108)   AS [startTime],    -- HH:mm
            CONVERT(CHAR(5), s.end_time,   108)   AS [endTime],      -- HH:mm
            --r.gate_id                             AS [gateId],
            g.gate_name                           AS [gateName],
            g.gate_type                           AS [gateType],
            JSON_QUERY(CASE WHEN ISJSON(g.location) = 1
                            THEN g.location
                       END)                       AS [location]      -- JSON object {lat, long}
        FROM dbo.Niv_Duty_Roaster_Guard AS r
            INNER JOIN dbo.Niv_Staff_Details AS sd
                    ON sd.staff_id = r.staff_id
                   AND sd.status   = 'A'
            LEFT JOIN dbo.Niv_Shift_Master AS s
                   ON s.society_id = r.soc_id
                  AND s.shift_id   = r.shift_id
                  AND s.status     = 'A'
            LEFT JOIN dbo.Niv_Gate_Details AS g
                   ON g.soc_id  = r.soc_id
                  AND g.gate_id = r.gate_id
                  AND g.status  = 'A'
            LEFT JOIN dbo.Niv_Vendor AS v
                   ON v.vendor_id = sd.vendor_id
        WHERE r.staff_id = @StaffId
        ORDER BY r.duty_date ASC
        FOR JSON PATH, INCLUDE_NULL_VALUES
    );
    ---------------------------------------------------------------------------
    -- Step 3: Return an empty array instead of NULL when nothing is found
    ---------------------------------------------------------------------------
    RETURN ISNULL(@Result, N'[]');
END;
GO
