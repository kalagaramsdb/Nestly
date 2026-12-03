/****** Object:  UserDefinedFunction [dbo].[fn_GetSocietyStructure]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-09-21
-- Modified:    Venkata Ramana
-- Modified:    
-- Description: Returns the complete structure of a society as a single
--              JSON document (Towers -> Floors -> Units).
--              Only ACTIVE records are returned:
--                  Niv_Towers.isactive = 'A'
--                  Niv_Floors.isactive = 'A'
--                  Niv_Units.status    = 'A'
--
--              Response uses a standard API envelope:
--                  statusCode : HTTP status code
--                  status     : "success" | "error"
--                  message    : Human-readable summary
--                  data       : Payload (null on error)
--                  errors     : Array of error objects (null on success)
--                  meta       : API version and UTC timestamp
--
-- HTTP status codes used:
--                  200 OK           - Society structure returned
--                  400 Bad Request  - @soc_id is NULL, zero or negative
--                  404 Not Found    - No active towers exist for @soc_id
--                  (500 cannot be raised inside a function. See NOTE 1.)
--
-- Parameters:
--                  @soc_id INT - Society identifier (mandatory, > 0)
--
-- Returns:     NVARCHAR(MAX) - JSON document (see the envelope above)
--
-- Usage:       SELECT dbo.fn_GetSocietyStructure(33) AS json_response;
--
-- NOTES:
--   1. T-SQL functions do not allow TRY...CATCH, so an unexpected failure
--      (HTTP 500) must be handled by the caller or by a wrapper
--      stored procedure.
--   2. WITH (NOLOCK) is retained to match the existing convention. It
--      permits dirty reads. Prefer READ_COMMITTED_SNAPSHOT for
--      consistent, non-blocking reads.
--   3. Normalisation (BCNF) observations on the schema:
--        a. Niv_Floors.soc_id and Niv_Units.soc_id / tower_id are
--           functionally dependent on the tower (tower_id -> soc_id).
--           Storing them in child tables is redundant and violates
--           BCNF. This function derives society ownership only through
--           Niv_Towers, so the redundant columns are never used to
--           filter or join.
--        b. Niv_Towers.total_floors is derived data (COUNT of active
--           floors). It can drift out of sync with Niv_Floors. It is
--           returned as stored; consider replacing it with a computed
--           value or a view.
--        c. unit_type_bhk is a repeating textual attribute. Consider a
--           lookup table (Niv_UnitTypes) referenced by a foreign key.
--        d. Floors are joined on (tower_id, floor_id). If floor_id is
--           unique only within a tower, it cannot be a standalone key.
--   4. Recommended indexes:
--        Niv_Towers (soc_id, isactive) INCLUDE (tower_name, tower_code, total_floors)
--        Niv_Floors (tower_id, isactive) INCLUDE (floor_number, floor_name)
--        Niv_Units  (tower_id, floor_id, status)
--                   INCLUDE (unit_number, unit_type_bhk, carpet_area, super_area)
--
-- Change log:
--   Date        | Author         | Description
--   ------------|----------------|-----------------------------------------------
--   2026-09-21  | Venkata Ramana | Initial version. Combined three queries into
--               |                | one nested JSON function.
--               |                | - Removed hardcoded tower_id / floor_id.
--               |                | - Input reduced to society ID only.
--               |                | - Added input validation and HTTP codes.
--               |                | - Added standard response envelope, camelCase keys.
--               |                | - Added deterministic ORDER BY clauses.
--               |                | - Empty floors/units return [] instead of null.
-- =============================================
CREATE   FUNCTION [dbo].[fn_GetSocietyStructure]
(
    @soc_id INT
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    -- -----------------------------------------------------------------
    -- Variable declarations
    -- -----------------------------------------------------------------
    DECLARE @status_code INT           = 200;
    DECLARE @status      NVARCHAR(10)  = N'success';
    DECLARE @message     NVARCHAR(200) = N'Society structure retrieved successfully.';
    DECLARE @towers      NVARCHAR(MAX) = NULL;   -- Towers -> Floors -> Units array
    DECLARE @data        NVARCHAR(MAX) = NULL;   -- "data" node of the envelope
    DECLARE @errors      NVARCHAR(MAX) = NULL;   -- "errors" node of the envelope
    DECLARE @timestamp   NVARCHAR(30)  = CONVERT(NVARCHAR(30), SYSUTCDATETIME(), 127) + N'Z';
    -- -----------------------------------------------------------------
    -- Step 1: Validate input -> 400 Bad Request
    -- -----------------------------------------------------------------
    IF @soc_id IS NULL OR @soc_id <= 0
    BEGIN
        SET @status_code = 400;
        SET @status      = N'error';
        SET @message     = N'Invalid request.';
        SET @errors      = N'[{"code":"INVALID_SOCIETY_ID","field":"societyId","message":"societyId is required and must be a positive integer."}]';
    END
    ELSE
    BEGIN
        -- -------------------------------------------------------------
        -- Step 2: Build Towers -> Floors -> Units in a single pass.
        --         Returns NULL when the society has no active towers.
        -- -------------------------------------------------------------
        SET @towers =
        (
            SELECT
                t.tower_id     AS towerId,
                t.tower_name   AS towerName,
                t.tower_code   AS towerCode,
                t.total_floors AS totalFloors,
                -- Floors of the tower
                JSON_QUERY(ISNULL((
                    SELECT
                        f.floor_id     AS floorId,
                        f.floor_number AS floorNumber,
                        f.floor_name   AS floorName,
                        -- Units of the floor
                        JSON_QUERY(ISNULL((
                            SELECT
                                u.units_id as Units_ID,
                                u.unit_number   AS unitNumber,
                                u.unit_type_bhk AS unitTypeBhk,
                                u.carpet_area   AS carpetArea,
                                u.super_area    AS superArea
                            FROM Niv_Units AS u WITH (NOLOCK)
                            WHERE u.status   = 'A'
                              AND u.tower_id = f.tower_id
                              AND u.floor_id = f.floor_id
                            ORDER BY u.unit_number
                            FOR JSON PATH, INCLUDE_NULL_VALUES
                        ), N'[]')) AS units
                    FROM Niv_Floors AS f WITH (NOLOCK)
                    WHERE f.isactive = 'A'
                      AND f.tower_id = t.tower_id
                    ORDER BY f.floor_number
                    FOR JSON PATH, INCLUDE_NULL_VALUES
                ), N'[]')) AS floors
            FROM Niv_Towers AS t WITH (NOLOCK)
            WHERE t.isactive = 'A'
              AND t.soc_id   = @soc_id
            ORDER BY t.tower_id
            FOR JSON PATH, INCLUDE_NULL_VALUES
        );
        -- -------------------------------------------------------------
        -- Step 3: Decide between 404 Not Found and 200 OK
        -- -------------------------------------------------------------
        IF @towers IS NULL
        BEGIN
            SET @status_code = 404;
            SET @status      = N'error';
            SET @message     = N'No active towers found for the given society.';
            SET @errors      = N'[{"code":"SOCIETY_NOT_FOUND","field":"societyId","message":"No active towers exist for the supplied societyId."}]';
        END
        ELSE
        BEGIN
            SET @data =
            (
                SELECT
                    @soc_id AS societyId,
                    JSON_QUERY(@towers) AS towers
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
            );
        END
    END
    -- -----------------------------------------------------------------
    -- Step 4: Assemble and return the response envelope
    -- -----------------------------------------------------------------
    RETURN
    (
        SELECT
            @status_code        AS statusCode,
            @status             AS [status],
            @message            AS [message],
            JSON_QUERY(@data)   AS [data],
            JSON_QUERY(@errors) AS errors
            --JSON_QUERY((
            --    SELECT
            --        N'v1'      AS apiVersion,
            --        @timestamp AS [timestamp]
            --    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            --))                  AS meta
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
END
GO
