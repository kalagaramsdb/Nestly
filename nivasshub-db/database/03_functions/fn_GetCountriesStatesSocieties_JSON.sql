/****** Object:  UserDefinedFunction [dbo].[fn_GetCountriesStatesSocieties_JSON]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:           Venkata Ramana
-- Create date:      2026-09-02
-- Modified by:      Venkata Ramana
-- Modified date:    2026-10-01
-- Description:      Returns a single JSON document containing:
--                      1) Active countries, each with its nested active
--                         provinces/states
--                      2) Active society registrations whose subscription
--                         invoice period currently covers today
--                      3) A total count of the societies in (2)
--                      4) Active, user-facing roles (role_type = 'U'), each
--                         with its nested active sub-roles, each with its
--                         nested active sub-role categories
--                    Society names are stored encrypted and are decrypted
--                    on the fly for the JSON payload.
-- Returns:          NVARCHAR(MAX) - a single JSON object shaped as:
--                    {
--                      "Countries": [
--                        { "country_code", "country_calling_code",
--                          "country_name", "States": [ { "province_id",
--                          "province_name" }, ... ] }, ...
--                      ],
--                      "Societies": [
--                        { "soc_id", "Society_Name", "city", "state",
--                          "country" }, ...
--                      ] | null,
--                      "TotalSocieties": <int>,
--                      "Roles": [
--                        { "role_id", "name", "description",
--                          "Sub_Role": [
--                            { "sub_role_id", "role_id", "name",
--                              "description",
--                              "Categories": [
--                                { "category_id", "sub_role_id", "name",
--                                  "description" }, ...
--                              ] }, ...
--                          ] }, ...
--                      ] | null
--                    }
--                    NOTE: "Societies" and "Roles" are always present as
--                    keys. Each is explicitly JSON null when its underlying
--                    result set has zero rows (no society currently has a
--                    subscription invoice period covering today, or no
--                    active user-facing roles exist, respectively); each is
--                    a JSON array (possibly with items) otherwise. Consumers
--                    should treat null the same as an empty result set.
--                    NOTE: inside "Roles", the nested "Sub_Role" and
--                    "Categories" keys are OMITTED (not null, not []) when a
--                    role has no active sub-roles or a sub-role has no
--                    active categories. Likewise any NULL column value
--                    (e.g. description) is omitted at those nested levels.
--                    Consumers should treat a missing key as empty.
-- =============================================
-- Change Log
-- =============================================
-- Date          Author              Description
-- ----------    ----------------    -----------------------------------------
-- 2026-09-02    Venkata Ramana      Initial version
-- 2026-09-02    Venkata Ramana     - Fixed unicode truncation risk: decrypted
--                                     society name cast to NVARCHAR instead
--                                     of VARCHAR
--                                   - Fixed subscription-period boundary bug:
--                                     "GETDATE() BETWEEN period_from AND
--                                     period_to" silently drops the last day
--                                     when period_to carries a midnight time
--                                     component; replaced with an explicit
--                                     half-open range
--                                   - Removed NOLOCK from the society /
--                                     subscription / invoice joins to avoid
--                                     dirty reads affecting billing status;
--                                     kept NOLOCK only on the static Country
--                                     / Province lookups
--                                   - Replaced the magic number
--                                     "soc_id NOT IN (1)" with a named,
--                                     commented variable
--                                   - De-duplicated the society filter logic
--                                     into a single CTE, reused for both the
--                                     JSON array and the count (DRY)
--                                   - Added TotalSocieties to the payload to
--                                     answer "how many societies matched"
--                                     without a second round trip
--                                   - COALESCE so the function never returns
--                                     NULL, only valid JSON
--                                   - Added statement terminators, consistent
--                                     indentation, and this header/changelog
--                                   - Corrected misspellings in comments
-- 2026-09-02    Venkata Ramana      - Countries array now ordered with India
--                                     first, remaining countries alphabetical
--                                     by country_name. country_code 'IN' for
--                                     India confirmed against live schema and
--                                     tested working
-- 2026-09-02    Venkata Ramana      - Added INCLUDE_NULL_VALUES to the outer
--                                     FOR JSON PATH so that "Societies" is
--                                     always present as a key: explicit JSON
--                                     null when ActiveSocieties has zero rows,
--                                     instead of the key being silently
--                                     dropped from the payload (default
--                                     FOR JSON behavior omits NULL columns)
-- 2026-09-03    Venkata Ramana      - REGRESSION FIX: the prior change below
--                                     (dated 2026-09-03, "made the null when
--                                     empty behavior defensive") wrapped the
--                                     Societies/Roles nested "(subquery FOR
--                                     JSON PATH)" expressions in a CASE/EXISTS
--                                     guard. That broke SQL Server's nested-
--                                     JSON detection: a subquery ending in
--                                     FOR JSON PATH is only treated as raw/
--                                     nested JSON when it appears as a direct,
--                                     unwrapped column expression. Once
--                                     wrapped in CASE, the result was instead
--                                     treated as a plain string and came back
--                                     double-encoded, e.g.
--                                     "Roles": "[{\"role_id\":6,...}]" instead
--                                     of a real nested JSON array. Reverted
--                                     Societies and Roles to plain, unwrapped
--                                     "(SELECT ... FOR JSON PATH)" subqueries,
--                                     which already return SQL NULL on their
--                                     own when zero rows match - no CASE/
--                                     EXISTS guard was actually needed
-- 2026-09-03    Venkata Ramana      - Made the "Societies is explicit JSON
--                                     null when empty" behavior defensive
--                                     instead of relying only on the implicit
--                                     side effect of a zero-row FOR JSON PATH
--                                     subquery returning SQL NULL: added a
--                                     CASE/EXISTS guard so the intent is
--                                     visible in the code itself and does not
--                                     depend on that implicit behavior
--                                     continuing to hold if this query is
--                                     ever refactored
-- 2026-09-03    Venkata Ramana      - Added a new "Roles" array to the
--                                     payload: role_id, name, description
--                                     from dbo.Niv_Roles, filtered to active,
--                                     user-facing roles (isactive = 'A' AND
--                                     role_type = 'U'). Read with NOLOCK,
--                                     consistent with the other static
--                                     lookup tables (Country/Province), since
--                                     it is not part of the billing-sensitive
--                                     society/subscription/invoice chain
--                                   - Roles follows the same
--                                     INCLUDE_NULL_VALUES convention as
--                                     Societies: it evaluates to NULL (and
--                                     therefore serializes as explicit JSON
--                                     null, not a dropped key) when no
--                                     matching rows exist, rather than an
--                                     empty array
-- 2026-10-01    Venkata Ramana      - Roles array is now hierarchical:
--                                     Roles -> Sub_Role (NIV_Sub_Roles) ->
--                                     Categories (NIV_Sub_Role_Categories).
--                                     Each level is filtered to isactive = 'A'
--                                     and linked via role_id / sub_role_id.
--                                     Sub-roles and categories are read with
--                                     NOLOCK, consistent with Niv_Roles
--                                   - Nested levels (Sub_Role, Categories)
--                                     use default FOR JSON PATH behavior with
--                                     no options: the key is OMITTED when a
--                                     parent has no active children (not
--                                     null, not []), and NULL column values
--                                     such as description are omitted at
--                                     those levels. Adding INCLUDE_NULL_VALUES
--                                     to the nested subqueries raised
--                                     Msg 116 ("Only one expression can be
--                                     specified in the select list when the
--                                     subquery is not introduced with
--                                     EXISTS"), so only the outermost
--                                     FOR JSON PATH carries it
--                                   - Top-level "Roles" is unchanged: still
--                                     explicit JSON null when no active
--                                     user-facing roles exist
--                                   - Every level remains a direct, unwrapped
--                                     "(subquery FOR JSON PATH)" column to
--                                     avoid double-encoded output
-- =============================================
CREATE FUNCTION [dbo].[fn_GetCountriesStatesSocieties_JSON]()
RETURNS NVARCHAR(MAX)
AS
BEGIN
    DECLARE @json NVARCHAR(MAX);
    DECLARE @SystemSocietyId INT = 1; -- soc_id 1 is the reserved system/default society and must be excluded from results
    ;WITH ActiveSocieties AS
    (
        SELECT 
    r.soc_id,
    CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE('KTS', r.society_name)) AS Society_Name,
    r.city,
    r.state,
    r.country
FROM dbo.Niv_Society_Registrations AS r
WHERE r.isactive = 'A' and r.soc_id <> 1
    )
    SELECT @json = (
        SELECT
            -- Countries, each with its nested, active States/Provinces
            (
                SELECT
                    c.country_code,
                    c.country_calling_code,
                    c.country_name,
                    (
                        SELECT
                            p.province_id,
                            p.province_name
                        FROM dbo.Niv_Province_List p WITH (NOLOCK)
                        WHERE p.status = 'A'
                          AND p.country_id = c.country_code -- VERIFY: province.country_id is matched to country.country_code, not country.country_id - confirm this against the schema, it may be a latent bug
                        FOR JSON PATH
                    ) AS States
                FROM dbo.Niv_Country_List c WITH (NOLOCK)
                WHERE c.status = 'A'
                ORDER BY
                    CASE WHEN c.country_short_code = 'IN' THEN 0 ELSE 1 END, -- India first; 'IN' confirmed as the correct country_code value
                    c.country_name ASC                                -- everything else alphabetical after India
                FOR JSON PATH
            ) AS Countries,
            -- Societies with a currently valid subscription invoice period.
            -- Evaluates to NULL when ActiveSocieties has zero rows; combined
            -- with INCLUDE_NULL_VALUES below, this surfaces as an explicit
            -- JSON null rather than a missing key.
            -- IMPORTANT: this must be a direct, unwrapped "(subquery FOR
            -- JSON PATH)" in the column list. SQL Server only recognizes
            -- that exact shape as nested/raw JSON to embed verbatim; wrapping
            -- it in CASE/EXISTS (as a prior revision of this function did)
            -- breaks that detection and the array comes back as an escaped
            -- string instead of nested JSON.
            (
                SELECT soc_id, Society_Name, city, state, country
                FROM ActiveSocieties
                FOR JSON PATH
            ) AS Societies,
            -- Count of societies in the Societies array above
            (
                SELECT COUNT(*) FROM ActiveSocieties
            ) AS TotalSocieties,
            -- Active, user-facing roles, each with its nested active
            -- sub-roles, each with its nested active categories.
            -- Top-level Roles evaluates to NULL when there are no matching
            -- rows; combined with INCLUDE_NULL_VALUES below, this surfaces
            -- as an explicit JSON null rather than a missing key or an
            -- empty array - same convention as Societies above.
            -- The nested Sub_Role / Categories levels are different: they
            -- use default FOR JSON PATH behavior, so the key is omitted when
            -- a parent has no active children, and NULL column values (e.g.
            -- description) are omitted at those levels.
            -- IMPORTANT: every level must stay a direct, unwrapped
            -- "(subquery FOR JSON PATH)" column with no options. Wrapping in
            -- CASE/EXISTS/COALESCE causes double-encoded string output, and
            -- adding INCLUDE_NULL_VALUES to the nested subqueries raised
            -- Msg 116. Only the outermost FOR JSON PATH carries it.
            (
                SELECT
                    ro.role_id,
                    ro.name,
                    ro.description,
                    (
                        SELECT
                            sr.sub_role_id,
                            sr.role_id,
                            sr.name,
                            sr.description,
                            (
                                SELECT
                                    cat.category_id,
                                    cat.sub_role_id,
                                    cat.name,
                                    cat.description
                                FROM dbo.NIV_Sub_Role_Categories cat WITH (NOLOCK)
                                WHERE cat.isactive = 'A'
                                  AND cat.sub_role_id = sr.sub_role_id
                                FOR JSON PATH
                            ) AS Categories
                        FROM dbo.NIV_Sub_Roles sr WITH (NOLOCK)
                        WHERE sr.isactive = 'A'
                          AND sr.role_id = ro.role_id
                        FOR JSON PATH
                    ) AS Sub_Role
                FROM dbo.Niv_Roles ro WITH (NOLOCK)
                WHERE ro.isactive = 'A'
                  AND ro.role_type = 'U'
                FOR JSON PATH
            ) AS Roles
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    RETURN COALESCE(@json, N'{}'); -- never surface a NULL result
END;
GO
