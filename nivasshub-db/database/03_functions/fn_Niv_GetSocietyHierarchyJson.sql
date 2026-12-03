/****** Object:  UserDefinedFunction [dbo].[fn_Niv_GetSocietyHierarchyJson]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  29-Sep-2026
-- Modified by:  Venkata Ramana
-- Modified on:  29-Sep-2026
-- Description:  Returns the Niv master hierarchy as a JSON data payload.
--               The response envelope (success, statusCode, message) is
--               NOT built here; it is supplied by the calling stored
--               procedure dbo.usp_Niv_GetSocietyHierarchy.
--
--               Hierarchy 1 : Countries -> States
--               Hierarchy 2 : Societies -> Towers -> Floors -> Units
--
--               Business rules:
--                 1. Only active records are returned at every level
--                    (status = 'A' / isactive = 'A').
--                 2. Societies with no active tower (e.g. the "Super Admin"
--                    record, soc_id = 1, city = 'N.A.') are excluded, and
--                    the total count reflects the same filter.
--                 3. Society names are stored encrypted and are decrypted
--                    with DECRYPTBYPASSPHRASE.
--                 4. Empty child collections are returned as [] and never
--                    as null or a missing key.
--
-- Dependencies: Niv_Country_List, Niv_Province_List,
--               Niv_Society_Registrations, Niv_Towers, Niv_Floors, Niv_Units
--
-- Returns:      NVARCHAR(MAX) - JSON document in this format:
--               {
--                 "countries": { "total": n, "items": [ { ..., "states": [] } ] },
--                 "societies": { "total": n, "items": [ { ..., "towers": [
--                                { ..., "floors": [ { ..., "units": [] } ] } ] } ] }
--               }
--
-- Usage:        SELECT dbo.fn_Niv_GetSocietyHierarchyJson() AS data;
--
-- Change log
-- ---------------------------------------------------------------------------
-- Date         Author            Description
-- ---------------------------------------------------------------------------
-- 29-Sep-2026  Venkata Ramana    Initial version: countries/states and
--                                societies/towers/floors/units as JSON.
-- 29-Sep-2026  Venkata Ramana    Excluded societies without active towers
--                                (Super Admin record) from list and count.
-- 29-Sep-2026  Venkata Ramana    Added camelCase keys, { total, items }
--                                collections, ORDER BY, dbo schema prefix
--                                and standard comments.
-- 29-Sep-2026  Venkata Ramana    Removed response envelope (success,
--                                statusCode, message, timestamp). Status is
--                                now returned by the calling SP.
-- ---------------------------------------------------------------------------
-- =============================================
CREATE   FUNCTION [dbo].[fn_Niv_GetSocietyHierarchyJson]()
RETURNS NVARCHAR(MAX)
AS
BEGIN
    /* ------------------------------------------------------------------
       Variable declarations
       ------------------------------------------------------------------ */
    DECLARE @CountryTotal   INT;
    DECLARE @SocietyTotal   INT;
    DECLARE @CountriesJson  NVARCHAR(MAX);
    DECLARE @SocietiesJson  NVARCHAR(MAX);
    DECLARE @Response       NVARCHAR(MAX);
    /* ------------------------------------------------------------------
       1. Countries -> States
       ------------------------------------------------------------------ */
    SELECT @CountryTotal = COUNT(*)
    FROM   dbo.Niv_Country_List AS c WITH (NOLOCK)
    WHERE  c.status = 'A';
    SET @CountriesJson =
    (
        SELECT
            c.country_code          AS countryCode,
            c.country_name          AS countryName,
            c.country_calling_code  AS callingCode,
            ISNULL(JSON_QUERY((
                SELECT
                    p.province_id   AS stateId,
                    p.province_name AS stateName
                FROM   dbo.Niv_Province_List AS p WITH (NOLOCK)
                WHERE  p.status       = 'A'
                  AND  p.country_id = c.country_code      -- assumed FK
                ORDER BY p.province_name
                FOR JSON PATH
            )), '[]')               AS states
        FROM   dbo.Niv_Country_List AS c WITH (NOLOCK)
        WHERE  c.status = 'A'
        ORDER BY c.country_name
        FOR JSON PATH
    );
    /* ------------------------------------------------------------------
       2. Societies -> Towers -> Floors -> Units
          Only societies having at least one active tower are included.
       ------------------------------------------------------------------ */
    SELECT @SocietyTotal = COUNT(*)
    FROM   dbo.Niv_Society_Registrations AS s WITH (NOLOCK)
    WHERE  s.isactive = 'A'
      AND  EXISTS (SELECT 1
                   FROM   dbo.Niv_Towers AS t WITH (NOLOCK)
                   WHERE  t.soc_id   = s.soc_id
                     AND  t.isactive = 'A');
    SET @SocietiesJson =
    (
        SELECT
            s.soc_id                AS societyId,
            CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE('KTS', s.society_name))
                                    AS societyName,
            s.city                  AS city,
            ISNULL(JSON_QUERY((
                /* ---- Towers ---- */
                SELECT
                    t.tower_id      AS towerId,
                    t.tower_name    AS towerName,
                    t.total_floors  AS totalFloors,
                    t.total_units   AS totalUnits,
                    ISNULL(JSON_QUERY((
                        /* ---- Floors ---- */
                        SELECT
                            f.floor_id      AS floorId,
                            f.floor_number  AS floorNumber,
                            f.floor_name    AS floorName,
                            ISNULL(JSON_QUERY((
                                /* ---- Units ---- */
                                SELECT
                                    u.unit_number   AS unitNumber,
                                    u.unit_type_bhk AS unitTypeBhk
                                FROM   dbo.Niv_Units AS u WITH (NOLOCK)
                                WHERE  u.status   = 'A'
                                  AND  u.floor_id = f.floor_id
                                  AND  u.tower_id = f.tower_id
                                ORDER BY u.unit_number
                                FOR JSON PATH
                            )), '[]')       AS units
                        FROM   dbo.Niv_Floors AS f WITH (NOLOCK)
                        WHERE  f.isactive = 'A'
                          AND  f.tower_id = t.tower_id
                        ORDER BY f.floor_number
                        FOR JSON PATH
                    )), '[]')       AS floors
                FROM   dbo.Niv_Towers AS t WITH (NOLOCK)
                WHERE  t.isactive = 'A'
                  AND  t.soc_id   = s.soc_id
                ORDER BY t.tower_name
                FOR JSON PATH
            )), '[]')               AS towers
        FROM   dbo.Niv_Society_Registrations AS s WITH (NOLOCK)
        WHERE  s.isactive = 'A'
          AND  EXISTS (SELECT 1
                       FROM   dbo.Niv_Towers AS t WITH (NOLOCK)
                       WHERE  t.soc_id   = s.soc_id
                         AND  t.isactive = 'A')
        ORDER BY societyName
        FOR JSON PATH
    );
    /* ------------------------------------------------------------------
       3. Build the data payload (no status fields; the SP adds those)
       ------------------------------------------------------------------ */
    SET @Response =
    (
        SELECT
            JSON_QUERY((
                SELECT
                    @CountryTotal                            AS total,
                    JSON_QUERY(ISNULL(@CountriesJson, '[]')) AS items
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            ))                                               AS countries,
            JSON_QUERY((
                SELECT
                    @SocietyTotal                            AS total,
                    JSON_QUERY(ISNULL(@SocietiesJson, '[]')) AS items
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            ))                                               AS societies
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    RETURN @Response;
END
GO
