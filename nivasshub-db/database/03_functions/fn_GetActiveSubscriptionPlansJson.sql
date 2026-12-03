/****** Object:  UserDefinedFunction [dbo].[fn_GetActiveSubscriptionPlansJson]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- ============================================================================
-- Object   : dbo.fn_GetActiveSubscriptionPlansJson
-- Purpose  : Returns { "subscriptionPlans": [...], "roles": [...], "countries": [...] }
-- Author   : Venkata Ramana
-- Created date: 17/08/2026
-- Verified : Diagnostic query confirmed features_json rows are stored as
--            proper JSON objects (first_char = '{' for all sampled rows),
--            NOT double-encoded strings. The earlier JSON_VALUE-based
--            "unwrap" logic is removed — it solved a problem that doesn't
--            exist in this data and added unnecessary complexity.
-- Fix (native json column):
--   features_json is the native `json` type (SQL Server 2025 / Azure SQL).
--   FOR JSON PATH detects the json type automatically and embeds it
--   verbatim as nested JSON — no JSON_QUERY, NULLIF, or CAST needed.
--   Wrapping a native json column in JSON_QUERY(CAST(... AS NVARCHAR))
--   is redundant at best, and risks the engine treating it as plain text
--   if the CAST strips type metadata.
-- Update   : Added a third array, "countries", built from the country/
--            province lookup query. Provinces are nested under their
--            parent country (one row per country, provinces as a
--            sub-array) rather than a flat country-province cross join,
--            since that's the shape most JSON consumers expect. The old
--            comma-join syntax was replaced with an explicit JOIN, and
--            NOLOCK is applied to both tables (the original query only
--            had it on Niv_Province_List).
-- Update 2 : Added count fields — totalPlans, totalRoles, totalCountries
--            at the top level, and totalProvinces on each country object —
--            computed with COUNT(*) against the same filtered sets used
--            to build each array (so the counts always match array length).
-- ============================================================================
CREATE FUNCTION [dbo].[fn_GetActiveSubscriptionPlansJson]()
RETURNS NVARCHAR(MAX)
AS
BEGIN
    DECLARE @PlansJson     NVARCHAR(MAX);
    DECLARE @RolesJson     NVARCHAR(MAX);
    DECLARE @CountriesJson NVARCHAR(MAX);
    DECLARE @CombinedJson  NVARCHAR(MAX);
    DECLARE @Today         DATE = CAST(GETDATE() AS DATE);
    DECLARE @TotalPlans     INT;
    DECLARE @TotalRoles     INT;
    DECLARE @TotalCountries INT;
    ----------------------------------------------------------------------------
    -- Part 1: Active subscription plans
    ----------------------------------------------------------------------------
    SELECT @PlansJson = (
        SELECT
            p.subscription_plan_id,
            p.name,
            p.max_units,
            p.monthly_price,
            p.annual_price,
            p.validity_days,
            -- validity_days is VARCHAR at the source -> TRY_CONVERT to INT,
            -- bounds-checked (0-3650) BEFORE DATEADD to avoid Msg 8116 /
            -- DATEADD overflow from bad or oversized string values.
            CASE
                WHEN TRY_CONVERT(INT, p.validity_days) IS NULL THEN NULL
                WHEN TRY_CONVERT(INT, p.validity_days) < 0      THEN NULL
                WHEN TRY_CONVERT(INT, p.validity_days) > 3650   THEN NULL
                ELSE CAST(
                        DATEADD(DAY, TRY_CONVERT(INT, p.validity_days), @Today)
                     AS DATE)
            END AS expirydate_from_today,
            -- Native json column: select as-is. FOR JSON PATH detects the
            -- json type and nests it verbatim (no escaping, no wrapper).
            p.features_json
        FROM dbo.Niv_Subscription_Plans AS p
        WHERE p.is_active = N'A'
        FOR JSON PATH
    );
    SET @PlansJson = ISNULL(@PlansJson, N'[]');
    IF ISJSON(@PlansJson) = 0
        SET @PlansJson = N'[]';   -- fail-safe: never emit invalid JSON
    SELECT @TotalPlans = COUNT(*)
    FROM dbo.Niv_Subscription_Plans AS p
    WHERE p.is_active = N'A';
    ----------------------------------------------------------------------------
    -- Part 2: Active roles
    ----------------------------------------------------------------------------
    SELECT @RolesJson = (
        SELECT
            r.role_id as Role_ID,
            r.name        AS roleName,
            r.description AS roleDescription
        FROM dbo.Niv_Roles AS r
        WHERE r.isactive  = N'A'
          AND r.role_type = N'A'
        FOR JSON PATH
    );
    SET @RolesJson = ISNULL(@RolesJson, N'[]');
    IF ISJSON(@RolesJson) = 0
        SET @RolesJson = N'[]';   -- fail-safe: never emit invalid JSON
    SELECT @TotalRoles = COUNT(*)
    FROM dbo.Niv_Roles AS r
    WHERE r.isactive  = N'A'
      AND r.role_type = N'A';
    ----------------------------------------------------------------------------
    -- Part 3: Active countries, each with its active provinces nested
    ----------------------------------------------------------------------------
    SELECT @CountriesJson = (
        SELECT
            c.country_calling_code,
            c.country_name,
            c.country_short_code,
            (
                SELECT COUNT(*)
                FROM dbo.Niv_Province_List AS p WITH (NOLOCK)
                WHERE p.status = N'A'
                  AND p.country_id = c.country_code
            ) AS totalProvinces,
            JSON_QUERY((
                SELECT
                    p.province_id,
                    p.province_name
                FROM dbo.Niv_Province_List AS p WITH (NOLOCK)
                WHERE p.status = N'A'
                  AND p.country_id = c.country_code
                FOR JSON PATH
            )) AS provinces
        FROM dbo.Niv_Country_List AS c WITH (NOLOCK)
        WHERE c.status = N'A'
        ORDER BY c.country_name ASC
        FOR JSON PATH
    );
    SET @CountriesJson = ISNULL(@CountriesJson, N'[]');
    IF ISJSON(@CountriesJson) = 0
        SET @CountriesJson = N'[]';   -- fail-safe: never emit invalid JSON
    SELECT @TotalCountries = COUNT(*)
    FROM dbo.Niv_Country_List AS c WITH (NOLOCK)
    WHERE c.status = N'A';
    ----------------------------------------------------------------------------
    -- Part 4: Combine into a single JSON object
    ----------------------------------------------------------------------------
    SELECT @CombinedJson = (
        SELECT
            @TotalPlans                AS totalPlans,
            JSON_QUERY(@PlansJson)     AS subscriptionPlans,
            @TotalRoles                AS totalRoles,
            JSON_QUERY(@RolesJson)     AS roles,
            @TotalCountries            AS totalCountries,
            JSON_QUERY(@CountriesJson) AS countries
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    RETURN ISNULL(@CombinedJson,
        N'{"totalPlans":0,"subscriptionPlans":[],"totalRoles":0,"roles":[],"totalCountries":0,"countries":[]}');
END
GO
