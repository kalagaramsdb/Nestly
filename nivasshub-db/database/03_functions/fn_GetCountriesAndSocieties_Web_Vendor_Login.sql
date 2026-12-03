/****** Object:  UserDefinedFunction [dbo].[fn_GetCountriesAndSocieties_Web_Vendor_Login]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  2026-11-05
-- Modified by:  Venkata Ramana
-- Modified:     2026-11-05
-- Description:  Returns all active societies and all active countries as a
--               single JSON envelope, for populating dropdowns in
--               registration and onboarding screens.
--
--               Business rules:
--                 * Societies : only rows where isactive = 'A'.
--                               soc_id = 1 is excluded (reserved/system society).
--                 * Countries : only rows where status = 'A'.
--                 * society_name is stored encrypted (ENCRYPTBYPASSPHRASE)
--                   and is decrypted at read time.
--
-- Parameters:   None
--
-- Returns:      NVARCHAR(MAX) - JSON object (empty arrays when no data found):
--               {
--                 "status"  : "success",
--                 "code"    : 200,
--                 "message" : "Societies and countries retrieved successfully.",
--                 "data"    : {
--                   "societies" : [ { "societyId": 2, "societyName": "..." } ],
--                   "countries" : [ { "countryCode": "IN",
--                                     "countryName": "India",
--                                     "callingCode": "+91" } ]
--                 },
--                 "meta"    : { "societyCount": 1, "countryCount": 1 }
--               }
--
-- Usage:        SELECT dbo.fn_GetCountriesAndSocieties();
--
-- Dependencies: dbo.Niv_Society_Registrations, dbo.Niv_Country_List
--
-- Change log
-- ---------------------------------------------------------------------------
-- Date          Author           Description
-- ---------------------------------------------------------------------------
-- 2026-11-05    Venkata Ramana   Initial version.
-- 2026-11-05    Venkata Ramana   Added standard response envelope (status/code/
--                                message/data/meta); camelCase keys; removed
--                                NOLOCK; schema-qualified objects; added
--                                SCHEMABINDING, ORDER BY, INCLUDE_NULL_VALUES;
--                                fixed key-casing inconsistency; corrected
--                                spelling in comments.
-- =============================================
CREATE   FUNCTION [dbo].[fn_GetCountriesAndSocieties_Web_Vendor_Login]()
RETURNS NVARCHAR(MAX)
WITH SCHEMABINDING
AS
BEGIN
    DECLARE
        @Societies NVARCHAR(MAX),
        @Countries NVARCHAR(MAX);
    ---------------------------------------------------------------------------
    -- Active societies (soc_id = 1 is reserved and excluded)
    ---------------------------------------------------------------------------
    SET @Societies = ISNULL
    (
        (
            SELECT
                soc_id                                                  AS societyId,
                CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE('KTS', society_name))
                                                                        AS societyName
            FROM dbo.Niv_Society_Registrations
            WHERE isactive = 'A'
              AND soc_id  <> 1
            ORDER BY soc_id
            FOR JSON PATH, INCLUDE_NULL_VALUES
        ),
        N'[]'
    );
    ---------------------------------------------------------------------------
    -- Active countries
    ---------------------------------------------------------------------------
    SET @Countries = ISNULL
    (
        (
            SELECT
                country_code          AS countryCode,
                country_name          AS countryName,
                country_calling_code  AS callingCode
            FROM dbo.Niv_Country_List
            WHERE status = 'A'
            ORDER BY country_name
            FOR JSON PATH, INCLUDE_NULL_VALUES
        ),
        N'[]'
    );
    ---------------------------------------------------------------------------
    -- Standard response envelope
    ---------------------------------------------------------------------------
    RETURN
    (
        SELECT
            'success'                                              AS [status],
            200                                                    AS [code],
            'Societies and countries retrieved successfully.'      AS [message],
            JSON_QUERY(@Societies)                                 AS [data.societies],
            JSON_QUERY(@Countries)                                 AS [data.countries],
            (SELECT COUNT(*) FROM OPENJSON(@Societies))            AS [meta.societyCount],
            (SELECT COUNT(*) FROM OPENJSON(@Countries))            AS [meta.countryCount]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
END
GO
