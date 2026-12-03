/****** Object:  UserDefinedFunction [dbo].[FN_Guard_Login_Get]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  2026-10-24
-- Modified by:
-- Modified on:
-- Description:  Returns all active countries, each with its active
--               provinces, for the Guard login screen (country and
--               province dropdowns, calling-code selector).
--
--               Source tables:
--                 dbo.Niv_Country_List   (status = 'A')
--                 dbo.Niv_Province_List  (status = 'A')
--
--               Column mapping:
--                 Niv_Country_List.country_code        -> countryId (bigint key)
--                 Niv_Country_List.country_short_code  -> countryCode (e.g. 'IN')
--                 Niv_Province_List.country_id         -> FK to Niv_Country_List.country_code
--
--               Notes:
--                 * Countries are sorted by country name.
--                 * Provinces are sorted by province name.
--                 * A country with no active provinces returns "provinces": [].
--                 * Functions cannot use TRY/CATCH, so this function always
--                   returns the success envelope. Wrap it in a stored
--                   procedure if error envelopes are needed.
--
-- Parameters:   None
--
-- Returns:      NVARCHAR(MAX) - JSON in the standard response envelope:
--               {
--                 "success"    : true,
--                 "statusCode" : 200,
--                 "message"    : "Countries retrieved successfully.",
--                 "data"       : {
--                   "countries": [
--                     {
--                       "countryId"          : 91,
--                       "countryCode"        : "IN",
--                       "countryName"        : "India",
--                       "countryCallingCode" : "+91",
--                       "provinces": [
--                         { "provinceId": 1, "provinceName": "Telangana" }
--                       ]
--                     }
--                   ]
--                 },
--                 "errors"     : [],
--                 "meta"       : {
--                   "totalCountries" : 1,
--                   "timestamp"      : "2026-10-24T10:00:00.1234567Z",
--                   "apiVersion"     : "1.0"
--                 }
--               }
--
-- Usage:        SELECT dbo.FN_Guard_Login_Get() AS response;
--
-- Change log
-- ---------------------------------------------------------------
-- Date         Author            Description
-- ---------------------------------------------------------------
-- 2026-10-24   Venkata Ramana    Initial version.
-- =============================================
CREATE   FUNCTION [dbo].[FN_Guard_Login_Get] ()
RETURNS NVARCHAR(MAX)
AS
BEGIN
    -- -----------------------------------------
    -- Variable declarations
    -- -----------------------------------------
    DECLARE @countries_json  NVARCHAR(MAX);   -- Countries array with nested provinces
    DECLARE @total_countries INT;             -- Number of active countries returned
    DECLARE @response        NVARCHAR(MAX);   -- Final JSON response envelope
    -- -----------------------------------------
    -- Count the active countries (for meta)
    -- -----------------------------------------
    SELECT
        @total_countries = COUNT(1)
    FROM dbo.Niv_Country_List AS c WITH (NOLOCK)
    WHERE c.status = 'A';
    -- -----------------------------------------
    -- Build countries array with nested provinces
    --   * FOR JSON PATH returns NULL when there are no rows,
    --     so ISNULL falls back to an empty array.
    --   * JSON_QUERY stops the nested JSON from being
    --     escaped as a plain string.
    -- -----------------------------------------
    SET @countries_json = ISNULL(
        (
            SELECT
                c.country_code          AS countryId,
                c.country_short_code    AS countryCode,
                c.country_name          AS countryName,
                c.country_calling_code  AS countryCallingCode,
                JSON_QUERY(
                    ISNULL(
                        (
                            SELECT
                                p.province_id    AS provinceId,
                                p.province_name  AS provinceName
                            FROM dbo.Niv_Province_List AS p WITH (NOLOCK)
                            WHERE p.country_id = c.country_code
                              AND p.status     = 'A'
                            ORDER BY p.province_name
                            FOR JSON PATH
                        ),
                        N'[]'
                    )
                ) AS provinces
            FROM dbo.Niv_Country_List AS c WITH (NOLOCK)
            WHERE c.status = 'A'
            ORDER BY c.country_name
            FOR JSON PATH
        ),
        N'[]'
    );
    -- -----------------------------------------
    -- Build the standard response envelope
    -- -----------------------------------------
    SET @response =
    (
        SELECT
            CAST(1 AS BIT)                                    AS [success],
            200                                               AS [statusCode],
            N'Countries retrieved successfully.'              AS [message],
            JSON_QUERY(@countries_json)                       AS [data.countries],
            JSON_QUERY(N'[]')                                 AS [errors],
            @total_countries                                  AS [meta.totalCountries],
            CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z' AS [meta.timestamp],
            N'1.0'                                            AS [meta.apiVersion]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    RETURN @response;
END
GO
