/****** Object:  UserDefinedFunction [dbo].[fn_Niv_AddSocietyGet]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  06-Oct-2026
-- Modified:     Venkata Ramana - 06-Oct-2026 - Refactor, bug fixes, standard JSON envelope
-- Modified:     Venkata Ramana - 07-Oct-2026 - Added KYC documents collection
-- Description:  Returns all master data required by the "Add Society" screen
--               as a single JSON document wrapped in a standard API envelope.
--               Source data (active records only):
--                 1. countries      -> states
--                 2. societies      -> towers -> floors -> units
--                 3. roles          -> subRoles -> categories
--                 4. kycDocuments   -> active documents for user type 'UAS'
--
-- Parameters:   None
--
-- Returns:      NVARCHAR(MAX) - JSON document with the following shape:
--               {
--                 "success"    : true,
--                 "statusCode" : 200,
--                 "message"    : "Master data retrieved successfully.",
--                 "data"       : {
--                   "countries"    : [ { ..., "states": [ {...} ] } ],
--                   "societies"    : [ { ..., "towers": [ { ..., "floors": [ { ..., "units": [ {...} ] } ] } ] } ],
--                   "roles"        : [ { ..., "subRoles": [ { ..., "categories": [ {...} ] } ] } ],
--                   "kycDocuments" : [ {...} ]
--                 },
--                 "errors"     : null,
--                 "meta"       : { "version": "1.0", "generatedAtUtc": "<ISO-8601 UTC>" }
--               }
--
-- Notes:        * Empty child collections are returned as [] (never omitted or null).
--               * All keys are always present (NULL values are emitted as null)
--                 so the response contract stays stable for API consumers.
--               * Scalar functions cannot use TRY...CATCH, so an error envelope
--                 ("success": false) must be produced by the calling procedure/API.
--               * WITH (NOLOCK) is retained from the original queries (dirty reads possible).
--               * kycDocuments.isMandatory is a boolean; kycDocuments.mandatoryLabel
--                 carries the display text ('Mandatory Document' / 'Not Mandatory').
--               * kycDocuments.kycFor is the raw code ('U' = Owner, anything else = Tenant);
--                 kycDocuments.kycForLabel carries the display text ('Owner' / 'Tenant').
--
-- Usage:        SELECT dbo.fn_Niv_AddSocietyGet() AS Result;
--
-- Change Log
-- ---------------------------------------------------------------------------
-- Ver   Date         Author           Description
-- ---------------------------------------------------------------------------
-- 1.0   --           Venkata Ramana   Initial version (flat JSON: countries, societies, roles).
-- 1.1   06-Oct-2026  Venkata Ramana   - Wrapped output in standard envelope
--                                       (success, statusCode, message, data, errors, meta).
--                                     - Fixed missing soc_id in the society projection
--                                       (required to link towers to societies).
--                                     - Replaced hard-coded literals ('A', 'U', 1) with
--                                       named variables.
--                                     - Added dbo schema prefix to all objects.
--                                     - Added deterministic ORDER BY on every collection.
--                                     - Added INCLUDE_NULL_VALUES for a stable JSON contract.
--                                     - Normalised JSON keys to camelCase
--                                       (socId -> societyId, unitsId -> unitId).
--                                     - Removed redundant parent keys from children
--                                       (states.countryId, categories.subRoleId).
--                                     - Corrected spelling in header and comments.
-- 1.2   07-Oct-2026  Venkata Ramana   - Added data.kycDocuments (Niv_KYC_Document_Master,
--                                       user_type 'UAS').
-- 1.3   07-Oct-2026  Venkata Ramana   - Added kycFor / kycForLabel (Owner / Tenant) to
--                                       data.kycDocuments.
-- ---------------------------------------------------------------------------
-- Known issues / TODO
--   1. NIV_Sub_Roles has no role_id in the supplied schema, so every sub-role is
--      returned under every role. Add "AND sr.role_id = r.role_id" if the column exists.
--   2. Niv_Province_List.country_id is joined to Niv_Country_List.country_code.
--      Confirm this is the intended key.
--   3. The decryption passphrase is hard-coded. Move it to a secure store.
-- =============================================
CREATE   FUNCTION [dbo].[fn_Niv_AddSocietyGet]()
RETURNS NVARCHAR(MAX)
AS
BEGIN
    /* ------------------------------------------------------------------
       Constants
       ------------------------------------------------------------------ */
    DECLARE @ActiveFlag         CHAR(1)       = 'A';    -- Active record marker
    DECLARE @UserRoleType       CHAR(1)       = 'U';    -- Role type: user roles
    DECLARE @ExcludedSocietyId  INT           = 1;      -- System/default society to exclude
    DECLARE @KycUserType        VARCHAR(10)   = 'UAS';  -- KYC document user type
    DECLARE @DecryptPassphrase  VARCHAR(128)  = 'KTS';  -- TODO: move to a secure store (must stay VARCHAR, not NVARCHAR)
    RETURN
    (
        SELECT
            /* ---------- Envelope ---------- */
            CAST(1 AS BIT)                               AS success,
            200                                          AS statusCode,
            N'Master data retrieved successfully.'       AS message,
            /* ---------- data.countries { states {} } ---------- */
            JSON_QUERY(ISNULL((
                SELECT
                    c.country_code          AS countryCode,
                    c.country_calling_code  AS countryCallingCode,
                    c.country_name          AS countryName,
                    c.country_short_code    AS countryShortCode,
                    JSON_QUERY(ISNULL((
                        SELECT
                            p.province_id    AS provinceId,
                            p.province_name  AS provinceName
                        FROM dbo.Niv_Province_List AS p WITH (NOLOCK)
                        WHERE p.status     = @ActiveFlag
                          AND p.country_id = c.country_code  -- TODO: confirm join key
                        ORDER BY p.province_name
                        FOR JSON PATH, INCLUDE_NULL_VALUES
                    ), N'[]')) AS states
                FROM dbo.Niv_Country_List AS c WITH (NOLOCK)
                WHERE c.status = @ActiveFlag
                ORDER BY c.country_name
                FOR JSON PATH, INCLUDE_NULL_VALUES
            ), N'[]')) AS [data.countries],
            /* ---------- data.societies { towers { floors { units {} } } } ---------- */
            JSON_QUERY(ISNULL((
                SELECT
                    s.soc_id  AS societyId,
                    CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@DecryptPassphrase, s.society_name)) AS societyName,
                    s.city    AS city,
                    s.state   AS state,
                    JSON_QUERY(ISNULL((
                        SELECT
                            t.tower_id    AS towerId,
                            t.tower_name  AS towerName,
                            t.tower_code  AS towerCode,
                            JSON_QUERY(ISNULL((
                                SELECT
                                    f.floor_id      AS floorId,
                                    f.floor_number  AS floorNumber,
                                    f.floor_name    AS floorName,
                                    JSON_QUERY(ISNULL((
                                        SELECT
                                            u.units_id       AS unitId,
                                            u.unit_number    AS unitNumber,
                                            u.unit_type_bhk  AS unitTypeBhk
                                        FROM dbo.Niv_Units AS u WITH (NOLOCK)
                                        WHERE u.status   = @ActiveFlag
                                          AND u.soc_id   = f.soc_id
                                          AND u.tower_id = f.tower_id
                                          AND u.floor_id = f.floor_id
                                        ORDER BY u.unit_number
                                        FOR JSON PATH, INCLUDE_NULL_VALUES
                                    ), N'[]')) AS units
                                FROM dbo.Niv_Floors AS f WITH (NOLOCK)
                                WHERE f.isactive = @ActiveFlag
                                  AND f.soc_id   = t.soc_id
                                  AND f.tower_id = t.tower_id
                                ORDER BY f.floor_number
                                FOR JSON PATH, INCLUDE_NULL_VALUES
                            ), N'[]')) AS floors
                        FROM dbo.Niv_Towers AS t WITH (NOLOCK)
                        WHERE t.isactive = @ActiveFlag
                          AND t.soc_id   = s.soc_id
                        ORDER BY t.tower_name
                        FOR JSON PATH, INCLUDE_NULL_VALUES
                    ), N'[]')) AS towers
                FROM dbo.Niv_Society_Registrations AS s WITH (NOLOCK)
                WHERE s.isactive = @ActiveFlag
                  AND s.soc_id  <> @ExcludedSocietyId
                ORDER BY s.soc_id
                FOR JSON PATH, INCLUDE_NULL_VALUES
            ), N'[]')) AS [data.societies],
            /* ---------- data.roles { subRoles { categories {} } } ---------- */
            JSON_QUERY(ISNULL((
                SELECT
                    r.role_id      AS roleId,
                    r.name         AS name,
                    r.description  AS description,
                    JSON_QUERY(ISNULL((
                        SELECT
                            sr.sub_role_id  AS subRoleId,
                            sr.name         AS name,
                            sr.description  AS description,
                            JSON_QUERY(ISNULL((
                                SELECT
                                    sc.category_id  AS categoryId,
                                    sc.name         AS name,
                                    sc.description  AS description
                                FROM dbo.NIV_Sub_Role_Categories AS sc WITH (NOLOCK)
                                WHERE sc.isactive    = @ActiveFlag
                                  AND sc.sub_role_id = sr.sub_role_id
                                ORDER BY sc.name
                                FOR JSON PATH, INCLUDE_NULL_VALUES
                            ), N'[]')) AS categories
                        FROM dbo.NIV_Sub_Roles AS sr WITH (NOLOCK)
                        WHERE sr.isactive = @ActiveFlag  -- TODO: add role link if column exists
                        ORDER BY sr.name
                        FOR JSON PATH, INCLUDE_NULL_VALUES
                    ), N'[]')) AS subRoles
                FROM dbo.Niv_Roles AS r WITH (NOLOCK)
                WHERE r.isactive  = @ActiveFlag
                  AND r.role_type = @UserRoleType
                ORDER BY r.name
                FOR JSON PATH, INCLUDE_NULL_VALUES
            ), N'[]')) AS [data.roles],
            /* ---------- data.kycDocuments ---------- */
            JSON_QUERY(ISNULL((
                SELECT
                    k.document_name_id  AS documentNameId,
                    k.document_name     AS documentName,
                    k.document_code     AS documentCode,
                    k.description       AS description,
                    k.kyc_for           AS kycFor,
                    CASE WHEN k.kyc_for = 'U' THEN N'Owner' ELSE N'Tenant' END AS kycForLabel,
                    CASE WHEN k.is_mandatory = 'Y' THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS isMandatory,
                    CASE WHEN k.is_mandatory = 'Y' THEN N'Mandatory Document' ELSE N'Not Mandatory' END AS mandatoryLabel
                FROM dbo.Niv_KYC_Document_Master AS k WITH (NOLOCK)
                WHERE k.is_active  = @ActiveFlag
                  AND k.user_type  = @KycUserType
                ORDER BY k.document_name
                FOR JSON PATH, INCLUDE_NULL_VALUES
            ), N'[]')) AS [data.kycDocuments],
            /* ---------- Envelope: errors and metadata ---------- */
            CAST(NULL AS NVARCHAR(MAX))  AS errors,
            N'1.0'                       AS [meta.version],
            SYSUTCDATETIME()             AS [meta.generatedAtUtc]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
END
GO
