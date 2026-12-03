/****** Object:  UserDefinedFunction [dbo].[FN_Society_Parking_Slots_Get]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created By:   Venkata Ramana
-- Create Date:  2026-10-10
-- Modified By:  Venkata Ramana
-- Modified Date: 2026-10-14
-- Description:  Returns two separate structures as a single JSON document:
--
--               1) data.parkingSlots - parking hierarchy:
--                   Society > Tower > Parking Level > Parking Zone > Parking Slot
--
--               2) data.residents - resident hierarchy:
--                   Society > Tower > Floor > Resident (primary, relationship = SELF)
--
--               The response also carries a fixed lookup array of
--               allocation types (data.allocationTypes).
--
--               Access rules:
--                 - Admin 21 (super admin)  : all active societies are returned.
--                 - Any other admin         : only the society passed in
--                                             @society_id is returned.
--                 - Other admin without @society_id : error response.
--
--               Normalization (BCNF-style decomposition of the output):
--                 - Every fact appears exactly once in the response.
--                   Society attributes are held at society level, tower
--                   attributes at tower level, and so on down to slot.
--                 - Parking data and resident data are kept in separate
--                   arrays (data.parkingSlots, data.residents); neither
--                   array repeats facts held by the other.
--                 - Relationships follow the keys:
--                     Niv_Towers.soc_id                         -> society
--                     Niv_Towers.tower_id                       -> Niv_Operations_Parking_Zones.tower_id
--                     Niv_Operations_Parking_Zones.parking_zone -> Niv_Operations_Parking_Slots.zone_id
--                     Niv_Towers.tower_id                       -> Niv_Floors.tower_id
--                     Niv_Floors.floor_id                       -> Niv_Residents.floorid
--                     Niv_Residents.user_id                     -> Niv_Users.id
--
--               Response standards:
--                 - JSON envelope: status, message, data
--                 - camelCase property names
--                 - Empty collections are returned as [] (never null)
--
-- Source Tables:
--               Niv_Towers                    (tower master, source of society ids)
--               Niv_Operations_Parking_Zones  (zones, linked to tower and level)
--               Niv_Operations_Parking_Slots  (slots, linked to zone)
--               Niv_Floors                    (floors, linked to tower)
--               Niv_Residents                 (residents, relationship = SELF)
--               Niv_Users                     (resident name)
--               (allocationTypes is a fixed list inside the function; no table)
--
-- Parameters:
--               @admin_id    INT  - Admin identifier (required)
--               @society_id  INT  - Society identifier (required when
--                                   @admin_id is not the super admin)
--
-- Returns:      NVARCHAR(MAX) - JSON string
--
--               {
--                 "status": "success",
--                 "message": "Parking slots retrieved successfully",
--                 "data": {
--                   "parkingSlots": [
--                     {
--                       "societyId": 101,
--                       "towers": [
--                         {
--                           "towerId": 5,
--                           "towerCode": "T1",
--                           "towerName": "Tower 1",
--                           "parkingLevels": [
--                             {
--                               "parkingLevel": "B1",
--                               "zones": [
--                                 {
--                                   "zoneId": 12,
--                                   "zoneName": "Zone A",
--                                   "slots": [
--                                     { "slotNumber": "A-01", "slotType": "Car" }
--                                   ]
--                                 }
--                               ]
--                             }
--                           ]
--                         }
--                       ]
--                     }
--                   ],
--                   "residents": [
--                     {
--                       "societyId": 101,
--                       "towers": [
--                         {
--                           "towerId": 5,
--                           "towerCode": "T1",
--                           "towerName": "Tower 1",
--                           "floors": [
--                             {
--                               "floorId": 9,
--                               "floorName": "First Floor",
--                               "floorNumber": 1,
--                               "residents": [
--                                 { "residentId": 330, "userId": 77,
--                                   "name": "A Kumar", "unitId": 12 }
--                               ]
--                             }
--                           ]
--                         }
--                       ]
--                     }
--                   ],
--                   "allocationTypes": [
--                     { "allocationName": "Owned",    "allocationNameCode": "O" },
--                     { "allocationName": "Rented",   "allocationNameCode": "R" },
--                     { "allocationName": "Visitor",  "allocationNameCode": "V" },
--                     { "allocationName": "Reserved", "allocationNameCode": "R" }
--                   ]
--                 }
--               }
--
-- Usage:
--               SELECT dbo.FN_Society_Parking_Slots_Get(21, NULL);    -- super admin: all societies
--               SELECT dbo.FN_Society_Parking_Slots_Get(35, 101);     -- other admin: society 101 only
--
-- Notes:
--               - Requires SQL Server 2016 or later (FOR JSON, JSON_QUERY).
--               - Only active records are returned (status / isactive / is_active = 'A').
--               - NOLOCK is used for read-only access, as per the original queries.
--               - Society ids are derived from active towers, so a society
--                 with no active towers is not listed.
--               - This function does not verify that a non-super admin
--                 belongs to the requested society.
--               - allocationTypes is returned on success only; the error
--                 response keeps data = null.
--               - Rented and Reserved share the code 'R'.
--               - data.parkingSlots and data.residents are independent: a tower
--                 with no parking zones still appears in data.residents, and
--                 a tower with no floors still appears in data.parkingSlots.
--               - A floor with no primary residents is returned with
--                 residents = [].
--               - For the super admin, data.residents covers every society
--                 and can be large.
--
-- Change Log:
-- ---------------------------------------------------------------------------
-- Date          Author            Description
-- ---------------------------------------------------------------------------
-- 2026-10-10    Venkata Ramana    Initial version
-- 2026-10-10    Venkata Ramana    Replaced @society_id and @tower_id with
--                                 @admin_id; returns all societies of the admin
-- 2026-10-10    Venkata Ramana    Admin 21 returns all societies; other admins
--                                 return only the specific @society_id
--                                 Removed the assumed Niv_Admin_Societies table
-- 2026-10-11    Venkata Ramana    Added data.allocationTypes array (Owned,
--                                 Rented, Visitor, Reserved with codes) as a
--                                 fixed list built in the function; no table
-- 2026-10-14    Venkata Ramana    Added data.residents (Society > Tower > Floor >
--                                 Resident, relationship = SELF, active) as a
--                                 separate array; parking hierarchy renamed from
--                                 data.societies to data.parkingSlots
-- ---------------------------------------------------------------------------
-- =============================================
CREATE FUNCTION [dbo].[FN_Society_Parking_Slots_Get]
(
    @admin_id   INT,            -- Admin identifier (required)
    @society_id INT = NULL      -- Society identifier (required for non-super admins)
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    -- -----------------------------------------------------------------
    -- Variable declarations
    -- -----------------------------------------------------------------
    DECLARE @super_admin_id   INT = 21;     -- Admin with access to all societies
    DECLARE @parking_slots    NVARCHAR(MAX);  -- Society > Tower > Level > Zone > Slot
    DECLARE @residents        NVARCHAR(MAX);  -- Society > Tower > Floor > Resident
    DECLARE @allocation_types NVARCHAR(MAX);  -- Allocation type lookup list
    DECLARE @response         NVARCHAR(MAX);  -- Final JSON envelope
    -- -----------------------------------------------------------------
    -- Validation: non-super admins must supply a society
    -- -----------------------------------------------------------------
    IF @admin_id <> @super_admin_id AND @society_id IS NULL
    BEGIN
        RETURN
        (
            SELECT
                'error'                                         AS [status],
                'society_id is required for this admin'         AS [message],
                NULL                                            AS [data]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    -- -----------------------------------------------------------------
    -- Build the parking hierarchy
    -- -----------------------------------------------------------------
    SET @parking_slots =
    (
        -- Level 1: Societies (all for super admin, one for other admins)
        SELECT
            sa.society_id                           AS societyId,
            -- Level 2: Towers of the society
            JSON_QUERY
            (
                ISNULL
                (
                    (
                        SELECT
                            t.tower_id              AS towerId,
                            t.tower_code            AS towerCode,
                            t.tower_name            AS towerName,
                            -- Level 3: Parking levels of the tower
                            JSON_QUERY
                            (
                                ISNULL
                                (
                                    (
                                        SELECT
                                            lv.parking_level    AS parkingLevel,
                                            -- Level 4: Parking zones of the level
                                            JSON_QUERY
                                            (
                                                ISNULL
                                                (
                                                    (
                                                        SELECT
                                                            z.parking_zone  AS zoneId,
                                                            z.name          AS zoneName,
                                                            -- Level 5: Parking slots of the zone
                                                            -- Join key: slots.zone_id = zones.parking_zone
                                                            JSON_QUERY
                                                            (
                                                                ISNULL
                                                                (
                                                                    (
                                                                        SELECT
                                                                            s.slot_number   AS slotNumber,
                                                                            s.slot_type     AS slotType
                                                                        FROM Niv_Operations_Parking_Slots s WITH (NOLOCK)
                                                                        WHERE s.zone_id = z.parking_zone
                                                                          AND s.status  = 'A'
                                                                        ORDER BY s.slot_number
                                                                        FOR JSON PATH
                                                                    ),
                                                                    '[]'
                                                                )
                                                            ) AS slots
                                                        FROM Niv_Operations_Parking_Zones z WITH (NOLOCK)
                                                        WHERE z.society_id    = sa.society_id
                                                          AND z.tower_id      = t.tower_id
                                                          AND z.parking_level = lv.parking_level
                                                          AND z.status        = 'A'
                                                        ORDER BY z.parking_zone
                                                        FOR JSON PATH
                                                    ),
                                                    '[]'
                                                )
                                            ) AS zones
                                        -- Distinct parking levels available for the tower
                                        FROM
                                        (
                                            SELECT DISTINCT
                                                z1.parking_level
                                            FROM Niv_Operations_Parking_Zones z1 WITH (NOLOCK)
                                            WHERE z1.society_id = sa.society_id
                                              AND z1.tower_id   = t.tower_id
                                              AND z1.status     = 'A'
                                        ) lv
                                        ORDER BY lv.parking_level
                                        FOR JSON PATH
                                    ),
                                    '[]'
                                )
                            ) AS parkingLevels
                        FROM Niv_Towers t WITH (NOLOCK)
                        WHERE t.soc_id   = sa.society_id
                          AND t.isactive = 'A'
                        ORDER BY t.tower_name
                        FOR JSON PATH
                    ),
                    '[]'
                )
            ) AS towers
        -- Distinct active societies in scope for the admin
        FROM
        (
            SELECT DISTINCT
                tw.soc_id AS society_id
            FROM Niv_Towers tw WITH (NOLOCK)
            WHERE tw.isactive = 'A'
              AND
              (
                  @admin_id = @super_admin_id       -- Super admin: all societies
                  OR tw.soc_id = @society_id        -- Other admins: specific society only
              )
        ) sa
        ORDER BY sa.society_id
        FOR JSON PATH
    );
    -- -----------------------------------------------------------------
    -- Build the allocation type lookup list (fixed values, no table)
    -- -----------------------------------------------------------------
    SET @allocation_types =
    (
        SELECT
            v.allocation_name       AS allocationName,
            v.allocation_name_code  AS allocationNameCode
        FROM (VALUES
                (1, 'Owned',    'O'),
                (2, 'Rented',   'R'),
                (3, 'Visitor',  'V'),
                (4, 'Reserved', 'R')
             ) AS v (sort_order, allocation_name, allocation_name_code)
        ORDER BY v.sort_order
        FOR JSON PATH
    );
    -- -----------------------------------------------------------------
    -- Build the resident hierarchy (primary residents only)
    -- Society > Tower > Floor > Resident
    -- Same scope rules as parking: super admin = all, others = @society_id
    -- -----------------------------------------------------------------
    SET @residents =
    (
        -- Level 1: Societies
        SELECT
            sa.society_id                           AS societyId,
            -- Level 2: Towers of the society
            JSON_QUERY
            (
                ISNULL
                (
                    (
                        SELECT
                            t.tower_id              AS towerId,
                            t.tower_code            AS towerCode,
                            t.tower_name            AS towerName,
                            -- Level 3: Floors of the tower
                            JSON_QUERY
                            (
                                ISNULL
                                (
                                    (
                                        SELECT
                                            f.floor_id          AS floorId,
                                            f.floor_name        AS floorName,
                                            f.floor_number      AS floorNumber,
                                            -- Level 4: Primary residents of the floor
                                            JSON_QUERY
                                            (
                                                ISNULL
                                                (
                                                    (
                                                        SELECT
                                                            r.residents_id  AS residentId,
                                                            r.user_id       AS userId,
                                                            u.name          AS name,
                                                            r.unit_id       AS unitId
                                                        FROM Niv_Residents r WITH (NOLOCK)
                                                        JOIN Niv_Users u WITH (NOLOCK) ON u.id = r.user_id
                                                        WHERE r.floorid      = f.floor_id
                                                          AND r.towerid      = t.tower_id
                                                          AND r.soc_id       = sa.society_id
                                                          AND r.relationship = 'SELF'
                                                          AND r.is_active    = 'A'
                                                        ORDER BY r.residents_id
                                                        FOR JSON PATH
                                                    ),
                                                    '[]'
                                                )
                                            ) AS residents
                                        FROM Niv_Floors f WITH (NOLOCK)
                                        WHERE f.tower_id = t.tower_id
                                          AND f.soc_id   = sa.society_id
                                          AND f.isactive = 'A'
                                        ORDER BY f.floor_number
                                        FOR JSON PATH
                                    ),
                                    '[]'
                                )
                            ) AS floors
                        FROM Niv_Towers t WITH (NOLOCK)
                        WHERE t.soc_id   = sa.society_id
                          AND t.isactive = 'A'
                        ORDER BY t.tower_name
                        FOR JSON PATH
                    ),
                    '[]'
                )
            ) AS towers
        -- Distinct active societies in scope for the admin
        FROM
        (
            SELECT DISTINCT
                tw.soc_id AS society_id
            FROM Niv_Towers tw WITH (NOLOCK)
            WHERE tw.isactive = 'A'
              AND
              (
                  @admin_id = @super_admin_id       -- Super admin: all societies
                  OR tw.soc_id = @society_id        -- Other admins: specific society only
              )
        ) sa
        ORDER BY sa.society_id
        FOR JSON PATH
    );
    -- -----------------------------------------------------------------
    -- Wrap in the standard response envelope
    -- -----------------------------------------------------------------
    SET @response =
    (
        SELECT
            'success'                                       AS [status],
            'Parking slots retrieved successfully'          AS [message],
            JSON_QUERY(ISNULL(@parking_slots, '[]'))        AS [data.parkingSlots],
            JSON_QUERY(ISNULL(@residents, '[]'))            AS [data.residents],
            JSON_QUERY(ISNULL(@allocation_types, '[]'))     AS [data.allocationTypes]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    RETURN @response;
END
GO
