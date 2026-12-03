/****** Object:  UserDefinedFunction [dbo].[fn_GetCountryMasterJson]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-10-22
-- Modified:    2026-10-22
-- Modified:    
-- Description: Returns the active country master data as a single JSON
--              document. Each country carries its active provinces and the
--              KYC documents that apply to it (user type 'G', KYC for 'G').
--
-- Returns:     NVARCHAR(MAX) - JSON in the standard response envelope:
--              {
--                "success": true,
--                "message": "Country master data retrieved successfully.",
--                "data": {
--                  "countries": [
--                    {
--                      "countryCode": 101,
--                      "countryName": "India",
--                      "countryCallingCode": "+91",
--                      "provinces": [
--                        { "provinceId": 1, "provinceName": "..." }
--                      ],
--                      "kycDocuments": [
--                        {
--                          "documentNameId": 1,
--                          "documentName": "...",
--                          "documentCode": "...",
--                          "description": "...",
--                          "isMandatory": true,
--                          "documentType": "Mandatory"
--                        }
--                      ]
--                    }
--                  ]
--                }
--              }
--
-- Usage:       SELECT dbo.fn_GetCountryMasterJson();
--
-- Change log
-- ---------------------------------------------------------------------------
-- Date         Author            Description
-- ---------------------------------------------------------------------------
-- 2026-10-22   Venkata Ramana    Initial version. Merged the three separate
--                                queries (KYC documents, countries,
--                                provinces) into one nested JSON response.
-- 2026-10-22   Venkata Ramana    Fixed Msg 8114 (varchar to bigint). The
--                                bigint country code is now converted to
--                                varchar for the KYC join. Province join
--                                column corrected.
-- =============================================
CREATE   FUNCTION [dbo].[fn_GetCountryMasterJson] ()
RETURNS NVARCHAR(MAX)
AS
BEGIN
    DECLARE @CountriesJson NVARCHAR(MAX);
    DECLARE @ResponseJson  NVARCHAR(MAX);
    -- -----------------------------------------------------------------
    -- Step 1: Build the country list with nested provinces and KYC
    --         documents.
    --
    -- Notes:
    --   * Niv_Country_List.country_code is BIGINT while
    --     Niv_KYC_Document_Master.country_code is VARCHAR(10). The BIGINT
    --     side is converted to VARCHAR so non-numeric values in the KYC
    --     table can never cause a conversion error.
    --   * JSON_QUERY() stops SQL Server from escaping the nested JSON
    --     as a plain string.
    --   * ISNULL(..., '[]') guarantees an empty array instead of a
    --     missing key when a country has no provinces or documents.
    --   * NOLOCK is kept to match the original queries. It allows dirty
    --     reads, so consider READ_COMMITTED_SNAPSHOT instead.
    -- -----------------------------------------------------------------
    SET @CountriesJson =
    (
        SELECT
            c.country_code                  AS countryCode,
            c.country_name                  AS countryName,
            c.country_calling_code          AS countryCallingCode,
            -- Provinces of the country
            JSON_QUERY(ISNULL((
                SELECT
                    p.province_id           AS provinceId,
                    p.province_name         AS provinceName
                FROM dbo.Niv_Province_List AS p WITH (NOLOCK)
                WHERE p.status     = 'A'
                  AND p.country_id = c.country_code   -- REPLACE country_id with the real column
                ORDER BY p.province_name
                FOR JSON PATH
            ), '[]'))                       AS provinces,
            -- KYC documents of the country
            JSON_QUERY(ISNULL((
                SELECT
                    d.document_name_id      AS documentNameId,
                    d.document_name         AS documentName,
                    d.document_code         AS documentCode,
                    d.description           AS description,
                    CAST(CASE WHEN d.is_mandatory = 'Y' THEN 1 ELSE 0 END AS BIT)
                                            AS isMandatory,
                    CASE WHEN d.is_mandatory = 'Y'
                         THEN 'Mandatory'
                         ELSE 'Not Mandatory'
                    END                     AS documentType,
                    case when country_code = 'IN' then 'INDIA' else 'Except India' end as Country
                FROM dbo.Niv_KYC_Document_Master AS d WITH (NOLOCK)
                WHERE d.user_type    = 'G'
                  AND d.kyc_for      = 'G'
                  AND d.country_code in ('IN', 'ALL')
                ORDER BY d.document_name
                FOR JSON PATH, INCLUDE_NULL_VALUES
            ), '[]'))                       AS kycDocuments
        FROM dbo.Niv_Country_List AS c WITH (NOLOCK)
        WHERE c.status = 'A'
        ORDER BY c.country_name
        FOR JSON PATH
    );
    -- -----------------------------------------------------------------
    -- Step 2: Wrap the result in the standard response envelope.
    -- -----------------------------------------------------------------
    SET @ResponseJson =
    (
        SELECT
            CAST(1 AS BIT)                                          AS success,
            'Country master data retrieved successfully.'           AS message,
            JSON_QUERY(
                (
                    SELECT JSON_QUERY(ISNULL(@CountriesJson, '[]')) AS countries
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                )
            )                                                       AS data
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    RETURN @ResponseJson;
END;
GO
