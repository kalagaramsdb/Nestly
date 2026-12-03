/****** Object:  UserDefinedFunction [dbo].[fn_Get_Vehicle_Brands_Json]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  2026-10-12
-- Modified by:  
-- Modified on:  
-- Description:  Returns all active vehicle brands grouped by vehicle type
--               (2W = Two Wheeler, 4W = Four Wheeler) as a single JSON
--               document using a standard API response envelope.
--
-- Parameters:   None
--
-- Returns:      NVARCHAR(MAX) - JSON string with the following structure:
--               {
--                 "success"    : true,
--                 "statusCode" : 200,
--                 "message"    : "Vehicle brands retrieved successfully.",
--                 "data"       : {
--                     "2W" : [ { "brandId", "vehicleType", "vehicleTypeName", "vehicleBrand" } ],
--                     "4W" : [ { "brandId", "vehicleType", "vehicleTypeName", "vehicleBrand" } ]
--                 },
--                 "meta"       : {
--                     "totalCount", "twoWheelerCount", "fourWheelerCount", "generatedAtUtc"
--                 }
--               }
--
-- Notes:        1. Both "2W" and "4W" keys are always returned; they are
--                  empty arrays when no active brands exist.
--               2. A scalar function cannot use TRY...CATCH. If error
--                  handling is required, wrap this function in a stored
--                  procedure.
--               3. Requires SQL Server 2016 or later (FOR JSON).
--
-- Usage:        SELECT dbo.fn_Get_Vehicle_Brands_Json() AS Response;
--
-- Change Log:
--   Version  Date        Author           Description
--   -------  ----------  ---------------  ------------------------------------
--   1.0      2026-10-12  Venkata Ramana   Initial creation
--   1.1      2026-10-12  Venkata Ramana   Normalized to BCNF (type master join),
--                                         removed NOLOCK, added ORDER BY,
--                                         standard response envelope,
--                                         camelCase keys, schema qualification
--   1.2  2026-10-12  Venkata Ramana  Added @unitid parameter and parkingSlots
--                                    (active parking allocation for the unit)
-- Usage: SELECT dbo.fn_Get_Vehicle_Brands_Json(101) AS Response;
-- =============================================
CREATE FUNCTION [dbo].[fn_Get_Vehicle_Brands_Json]
(
    @unitid BIGINT
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    DECLARE @TwoWheelerJson     NVARCHAR(MAX);
    DECLARE @FourWheelerJson    NVARCHAR(MAX);
    DECLARE @ParkingJson        NVARCHAR(MAX);   -- JSON array of the unit's parking slot(s)
    DECLARE @TwoWheelerCount    INT = 0;
    DECLARE @FourWheelerCount   INT = 0;
    DECLARE @TotalCount         INT = 0;
    DECLARE @ParkingCount       INT = 0;
    DECLARE @Message            NVARCHAR(200);
    DECLARE @Result             NVARCHAR(MAX);
    -- Step 1: Active Two Wheeler brands
    SET @TwoWheelerJson =
        ISNULL((
            SELECT
                b.brand_id          AS brandId,
                b.vehicle_type      AS vehicleType,
                t.vehicle_type_name AS vehicleTypeName,
                b.vehicle_brand     AS vehicleBrand
            FROM dbo.Niv_Vehicle_Brand_Master AS b
            INNER JOIN dbo.Niv_Vehicle_Type_Master AS t
                    ON t.vehicle_type = b.vehicle_type
            WHERE b.isactive     = 'A'
              AND t.isactive     = 'A'
              AND b.vehicle_type = '2W'
            ORDER BY b.vehicle_brand
            FOR JSON PATH
        ), '[]');
    -- Step 2: Active Four Wheeler brands
    SET @FourWheelerJson =
        ISNULL((
            SELECT
                b.brand_id          AS brandId,
                b.vehicle_type      AS vehicleType,
                t.vehicle_type_name AS vehicleTypeName,
                b.vehicle_brand     AS vehicleBrand
            FROM dbo.Niv_Vehicle_Brand_Master AS b
            INNER JOIN dbo.Niv_Vehicle_Type_Master AS t
                    ON t.vehicle_type = b.vehicle_type
            WHERE b.isactive     = 'A'
              AND t.isactive     = 'A'
              AND b.vehicle_type = '4W'
            ORDER BY b.vehicle_brand
            FOR JSON PATH
        ), '[]');
    -- Step 3: Parking slot(s) allocated to the unit
    SET @ParkingJson =
        ISNULL((
            SELECT
                z.parking_zone  AS parkingZone,
                z.tower_id      AS towerId,
                z.name          AS zoneName,
                z.parking_level AS parkingLevel,
                s.slot_number   AS slotNumber,
                s.slot_type     AS slotType
            FROM dbo.Niv_Operations_Parking_Zones AS z
            INNER JOIN dbo.Niv_Operations_Parking_Slots AS s
                    ON s.zone_id = z.parking_zone
            WHERE s.status = 'A'
              AND z.status = 'A'
              AND s.parking_slot_id IN
                  (
                      SELECT a.slot_id
                      FROM dbo.Niv_Operations_Parking_Allocations AS a
                      WHERE a.unit_id = @unitid
                        AND a.status  = 'A'
                  )
            ORDER BY z.parking_zone, s.slot_number
            FOR JSON PATH
        ), '[]');
    -- Step 4: Counts for the meta section
    SELECT
        @TwoWheelerCount  = ISNULL(SUM(CASE WHEN b.vehicle_type = '2W' THEN 1 ELSE 0 END), 0),
        @FourWheelerCount = ISNULL(SUM(CASE WHEN b.vehicle_type = '4W' THEN 1 ELSE 0 END), 0)
    FROM dbo.Niv_Vehicle_Brand_Master AS b
    INNER JOIN dbo.Niv_Vehicle_Type_Master AS t
            ON t.vehicle_type = b.vehicle_type
    WHERE b.isactive = 'A'
      AND t.isactive = 'A';
    SET @TotalCount = @TwoWheelerCount + @FourWheelerCount;
    SELECT @ParkingCount = COUNT(*)
    FROM OPENJSON(@ParkingJson);
    -- Step 5: Response message
    SET @Message =
        CASE
            WHEN @TotalCount = 0 THEN N'No active vehicle brands found.'
            ELSE N'Vehicle brands retrieved successfully.'
        END;
    -- Step 6: Final response envelope
    SET @Result =
    (
        SELECT
            CAST(1 AS BIT)  AS success,
            200             AS statusCode,
            @Message        AS message,
            JSON_QUERY((
                SELECT
                    JSON_QUERY(@TwoWheelerJson)  AS [2W],
                    JSON_QUERY(@FourWheelerJson) AS [4W],
                    JSON_QUERY(@ParkingJson)     AS parkingSlots
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            )) AS data,
            JSON_QUERY((
                SELECT
                    @TotalCount       AS totalCount,
                    @TwoWheelerCount  AS twoWheelerCount,
                    @FourWheelerCount AS fourWheelerCount,
                    @ParkingCount     AS parkingSlotCount,
                    CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z' AS generatedAtUtc
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            )) AS meta
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    RETURN @Result;
END
GO
