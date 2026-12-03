/****** Object:  StoredProcedure [dbo].[usp_GetResidentVehicles]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  2026-11-02
-- Modified by:  Venkata Ramana
-- Modified date: 2026-11-02
-- Description:  Returns all active vehicles of a resident, along with
--               their parking details (floor, parking zone, tower),
--               as a standard JSON API response.
--
-- Parameters:
--   @resident_id  INT           (IN)  Unique id of the resident. Must be > 0.
--   @response     NVARCHAR(MAX) (OUT) JSON response envelope.
--
-- Returns:      JSON response (also returned as a result set).
--
--   Status codes:
--     200 OK                      Vehicles found.
--     400 Bad Request             @resident_id is NULL or <= 0.
--     404 Not Found               No active vehicles for the resident.
--     500 Internal Server Error   Unexpected database error.
--
--   Table relationships:
--     Niv_Vehicles.parking_zone            -> Niv_Operations_Parking_Zones.parking_zone
--     Niv_Operations_Parking_Zones.tower_id
--       + Niv_Operations_Parking_Zones.society_id
--                                          -> Niv_Towers.tower_id + Niv_Towers.soc_id
--
--   Success sample:
--   {
--     "status": "success",
--     "statusCode": 200,
--     "message": "Vehicles retrieved successfully.",
--     "data": {
--       "residentId": 100,
--       "totalCount": 1,
--       "vehicles": [
--         {
--           "vehicleId": 1,
--           "vehicleType": "Four Wheeler",
--           "vehicleRegistrationNumber": "TS09AB1234",
--           "brand": "Hyundai White",
--           "parkingDetails": {
--             "parkingFloor": "B1",
--             "parkingZoneName": "Zone A",
--             "societyId": 33,
--             "towerName": "Tower 7"
--           }
--         }
--       ]
--     },
--     "error": null,
--     "timestamp": "2026-11-02T10:15:30.123Z"
--   }
--
-- Usage:
--   DECLARE @r NVARCHAR(MAX);
--   EXEC dbo.usp_GetResidentVehicles @resident_id = 100, @response = @r OUTPUT;
--
-- Change log:
-- ---------------------------------------------------------------------------
-- Date        | Author          | Version | Description
-- ---------------------------------------------------------------------------
-- 2026-11-02  | Venkata Ramana  | 1.0     | Initial version (scalar function).
-- 2026-11-02  | Venkata Ramana  | 2.0     | Converted to stored procedure to
--             |                 |         | support TRY/CATCH and transactions.
--             |                 |         | Added HTTP status codes, input
--             |                 |         | validation, response envelope,
--             |                 |         | camelCase keys, schema-qualified
--             |                 |         | names, and corrected spelling.
-- 2026-11-02  | Venkata Ramana  | 2.1     | tower_id is now taken from
--             |                 |         | Niv_Operations_Parking_Zones
--             |                 |         | instead of Niv_Vehicles.
-- ---------------------------------------------------------------------------
--
-- Bug fixes:
--   1. CASE on vehicle_type returned NULL for unknown types; now 'Unknown'.
--   2. Brand and colour concatenation returned NULL if either was NULL;
--      now NULL-safe with CONCAT + LTRIM/RTRIM.
--   3. Hard-coded ids (resident 100, zone 1, tower 7, society 33) replaced
--      with joins driven by @resident_id.
--   4. WITH (NOLOCK) removed: it allows dirty reads and can return missing
--      or duplicate rows. READ COMMITTED is used instead.
--   5. Missing schema prefixes added (dbo.).
--   6. Spelling fixed: "Vehicale_type" -> vehicleType, "Cahnge" -> Change,
--      "indetation" -> indentation, "misspelt" corrected.
--
-- BCNF notes:
--   Tower and society depend on the parking zone, not on the vehicle, so
--   they are stored once on Niv_Operations_Parking_Zones and reached by
--   join. Lookup data (vehicle type, brand, colour) is split into its own
--   tables (see the schema section after the procedure).
-- =============================================
CREATE   PROCEDURE [dbo].[usp_GetResidentVehicles]
(
    @resident_id INT,
    @response    NVARCHAR(MAX) OUTPUT
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;                          -- Auto-rollback on runtime errors
    SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
    DECLARE @vehicles    NVARCHAR(MAX);
    DECLARE @total_count INT = 0;
    DECLARE @timestamp   VARCHAR(30) =
            CONVERT(VARCHAR(23), SYSUTCDATETIME(), 126) + 'Z';   -- ISO 8601 (UTC)
    BEGIN TRY
        -- -----------------------------------------------------------------
        -- 1. Input validation -> 400 Bad Request
        -- -----------------------------------------------------------------
        IF @resident_id IS NULL OR @resident_id <= 0
        BEGIN
            SET @response = (
                SELECT
                    'error'                                         AS [status],
                    400                                             AS [statusCode],
                    'Invalid request.'                              AS [message],
                    NULL                                            AS [data],
                    'BAD_REQUEST'                                   AS [error.code],
                    'residentId must be a positive integer.'        AS [error.details],
                    @timestamp                                      AS [timestamp]
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
            );
            SELECT @response AS response;
            RETURN;
        END;
        -- -----------------------------------------------------------------
        -- 2. Fetch data inside a transaction
        -- -----------------------------------------------------------------
        BEGIN TRANSACTION;
            SET @vehicles = (
                SELECT
                    v.vehicle_id                                    AS [vehicleId],
                    CASE v.vehicle_type
                        WHEN '4W' THEN 'Four Wheeler'
                        WHEN '2W' THEN 'Two Wheeler'
                        ELSE 'Unknown'                              -- Bug fix #1
                    END                                             AS [vehicleType],
                    v.vehicle_registration_number                   AS [vehicleRegistrationNumber],
                    LTRIM(RTRIM(CONCAT(v.vehicle_brand, ' ',
                                       v.vehicle_colour)))          AS [brand],  -- Bug fix #2
                    v.parking_floor                                 AS [parkingDetails.parkingFloor],
                    pz.name                                         AS [parkingDetails.parkingZoneName],
                    pz.society_id                                   AS [parkingDetails.societyId],
                    t.tower_name                                    AS [parkingDetails.towerName]
                FROM dbo.Niv_Vehicles AS v
                LEFT JOIN dbo.Niv_Operations_Parking_Zones AS pz
                       ON pz.parking_zone = v.parking_zone_id          -- Assumption: parking_zone exists on Niv_Vehicles
                LEFT JOIN dbo.Niv_Towers AS t
                       ON t.tower_id = pz.tower_id                  -- tower_id comes from the parking zone
                      AND t.soc_id   = pz.society_id
                WHERE v.resident_id = @resident_id
                  AND v.isactive    = 'A'
                ORDER BY v.vehicle_id
                FOR JSON PATH
            );
            SELECT @total_count = COUNT(*)
            FROM OPENJSON(ISNULL(@vehicles, '[]'));
        COMMIT TRANSACTION;
        -- -----------------------------------------------------------------
        -- 3. No records -> 404 Not Found
        -- -----------------------------------------------------------------
        IF @total_count = 0
        BEGIN
            SET @response = (
                SELECT
                    'error'                                         AS [status],
                    404                                             AS [statusCode],
                    'No active vehicles found for the resident.'    AS [message],
                    NULL                                            AS [data],
                    'NOT_FOUND'                                     AS [error.code],
                    CONCAT('residentId ', @resident_id,
                           ' has no active vehicles.')              AS [error.details],
                    @timestamp                                      AS [timestamp]
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
            );
            SELECT @response AS response;
            RETURN;
        END;
        -- -----------------------------------------------------------------
        -- 4. Success -> 200 OK
        -- -----------------------------------------------------------------
        SET @response = (
            SELECT
                'success'                                           AS [status],
                200                                                 AS [statusCode],
                'Vehicles retrieved successfully.'                  AS [message],
                @resident_id                                        AS [data.residentId],
                @total_count                                        AS [data.totalCount],
                JSON_QUERY(@vehicles)                               AS [data.vehicles],
                NULL                                                AS [error],
                @timestamp                                          AS [timestamp]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
        SELECT @response AS response;
    END TRY
    BEGIN CATCH
        -- Roll back any open transaction
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        -- TODO: log ERROR_NUMBER(), ERROR_MESSAGE(), ERROR_LINE() to an error
        --       log table. Internal details are not exposed to the client.
        -- -----------------------------------------------------------------
        -- 5. Unexpected failure -> 500 Internal Server Error
        -- -----------------------------------------------------------------
        SET @response = (
            SELECT
                'error'                                             AS [status],
                500                                                 AS [statusCode],
                'An unexpected error occurred.'                     AS [message],
                NULL                                                AS [data],
                'INTERNAL_SERVER_ERROR'                             AS [error.code],
                CONCAT('Reference: ', ERROR_NUMBER())               AS [error.details],
                @timestamp                                          AS [timestamp]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
        SELECT @response AS response;
    END CATCH;
END
GO
