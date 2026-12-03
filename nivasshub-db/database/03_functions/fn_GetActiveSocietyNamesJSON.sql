/****** Object:  UserDefinedFunction [dbo].[fn_GetActiveSocietyNamesJSON]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:      Venkata Ramana
-- Create date: 11/08/2026
-- Modified:    Added Country list JSON array
-- Modified:    Added TotalSocieties and TotalCountries counts
-- Description: Returns a JSON object containing two arrays plus
--              their respective counts:
--              1. "TotalSocieties" - count of active societies.
--              2. "Societies" - Society ID and decrypted Society Name
--                 for all currently active societies 
--                 (Niv_Society_Registrations, isactive = 'A').
--                 Society_Name is stored encrypted (via ENCRYPTBYPASSPHRASE)
--                 and is decrypted here using DecryptByPassPhrase with the
--                 passphrase 'KTS'.
--              3. "TotalCountries" - count of active countries.
--              4. "Countries" - Country name, short code, and calling code
--                 for all active countries (Niv_Country_list, status = 'A').
--
-- Returns:     NVARCHAR(MAX) - JSON object, e.g.:
--              {
--                  "TotalSocieties": 2,
--                  "Societies": [
--                      {"Society_ID": 1, "Society_Name": "ABC Society"},
--                      {"Society_ID": 2, "Society_Name": "XYZ Society"}
--                  ],
--                  "TotalCountries": 2,
--                  "Countries": [
--                      {"country_name": "India", "country_short_Code": "IN", "country_calling_Code": "91"},
--                      {"country_name": "USA", "country_short_Code": "US", "country_calling_Code": "1"}
--                  ]
--              }
-- =============================================
CREATE FUNCTION [dbo].[fn_GetActiveSocietyNamesJSON]
(
    -- No input parameters required for this version.
    -- (Add parameters here if filtering is needed in future, 
    --  e.g. @SocietyId INT = NULL)
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    -- ---------------------------------------------------------
    -- Variable declaration
    -- @SocietiesJson:   JSON array for active societies.
    -- @CountriesJson:   JSON array for active countries.
    -- @TotalSocieties:  Count of active societies.
    -- @TotalCountries:  Count of active countries.
    -- @JsonResult:      Final combined JSON object.
    -- ---------------------------------------------------------
    DECLARE @SocietiesJson NVARCHAR(MAX);
    DECLARE @CountriesJson NVARCHAR(MAX);
    DECLARE @TotalSocieties INT;
    DECLARE @TotalCountries INT;
    DECLARE @JsonResult NVARCHAR(MAX);
    -- ---------------------------------------------------------
    -- 1. Get the count of active societies.
    -- ---------------------------------------------------------
    SELECT @TotalSocieties = COUNT(*)
    FROM dbo.Niv_Society_Registrations
    WHERE isactive = 'A';
    -- ---------------------------------------------------------
    -- 2. Build the Societies JSON array.
    --    - Decrypt Society Name using passphrase 'KTS'.
    --    - Filter only active records (isactive = 'A').
    --    - Order by decrypted name, descending.
    -- ---------------------------------------------------------
    SELECT @SocietiesJson = (
        SELECT 
            soc_id AS Society_ID,
            CONVERT(
                VARCHAR(MAX), 
                DecryptByPassPhrase('KTS', society_name)
            ) AS Society_Name
        FROM dbo.Niv_Society_Registrations
        WHERE isactive = 'A' 
        ORDER BY CONVERT(
                VARCHAR(MAX), 
                DecryptByPassPhrase('KTS', society_name)
            ) DESC
        FOR JSON PATH
    );
    -- ---------------------------------------------------------
    -- 3. Get the count of active countries.
    -- ---------------------------------------------------------
    SELECT @TotalCountries = COUNT(*)
    FROM dbo.Niv_Country_list WITH (NOLOCK)
    WHERE status = 'A';
    -- ---------------------------------------------------------
    -- 4. Build the Countries JSON array.
    --    - Filter only active records (status = 'A').
    --    - Order by country name, ascending.
    -- ---------------------------------------------------------
    SELECT @CountriesJson = (
        SELECT 
            country_name,
            country_short_Code,
            country_calling_Code
        FROM dbo.Niv_Country_list WITH (NOLOCK)
        WHERE status = 'A'
        ORDER BY country_name
        FOR JSON PATH
    );
    -- ---------------------------------------------------------
    -- 5. Combine counts and arrays into a single JSON object.
    --    ISNULL guards against NULL when a result set is empty,
    --    ensuring valid JSON ("[]") instead of a broken string.
    -- ---------------------------------------------------------
    SET @JsonResult = 
        N'{"TotalSocieties":' + CAST(ISNULL(@TotalSocieties, 0) AS NVARCHAR(20)) + 
        N',"Societies":' + ISNULL(@SocietiesJson, N'[]') + 
        N',"TotalCountries":' + CAST(ISNULL(@TotalCountries, 0) AS NVARCHAR(20)) + 
        N',"Countries":' + ISNULL(@CountriesJson, N'[]') + 
        N'}';
    -- ---------------------------------------------------------
    -- Return the combined JSON string.
    -- ---------------------------------------------------------
    RETURN @JsonResult;
END
GO
