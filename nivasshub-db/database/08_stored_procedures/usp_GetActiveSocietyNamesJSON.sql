/****** Object:  StoredProcedure [dbo].[usp_GetActiveSocietyNamesJSON]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 11/08/2026
-- Modified:    Updated to match fn_GetActiveSocietyNamesJSON's new
--              output shape (JSON object with TotalSocieties,
--              Societies, TotalCountries, Countries) instead of
--              the old plain array. Counts are now read directly
--              from the function's JSON via JSON_VALUE instead of
--              OPENJSON key-counting (which was incorrectly
--              returning 4 - the number of top-level keys).
-- Description: Wrapper stored procedure that calls 
--              fn_GetActiveSocietyNamesJSON() and returns a 
--              single JSON object containing HTTP-style 
--              StatusCode, StatusMessage, TotalSocieties,
--              ActiveSocieties array, TotalCountries, and
--              ActiveCountries array.
--
-- HTTP Codes used:
--   200 OK                   - data retrieved successfully
--   404 Not Found             - query succeeded but no active
--                                societies AND no active countries found
--   500 Internal Server Error - unexpected error / exception
--
-- Usage:       EXEC dbo.usp_GetActiveSocietyNamesJSON;
-- =============================================
CREATE PROCEDURE [dbo].[usp_GetActiveSocietyNamesJSON]
AS
BEGIN
    -- Prevents extra result sets from interfering with SELECT statements
    SET NOCOUNT ON;
    BEGIN TRY
        -- ---------------------------------------------------------
        -- Variable declaration
        -- @JsonOutput:      JSON object returned by the function,
        --                   e.g. {"TotalSocieties":2,"Societies":[...],
        --                   "TotalCountries":2,"Countries":[...]}
        -- @StatusCode:      HTTP-style status code (200, 404, 500, etc.)
        -- @StatusMessage:   human-readable description of the result
        -- @TotalSocieties:  count of active societies (from function JSON)
        -- @TotalCountries:  count of active countries (from function JSON)
        -- @FinalJson:       single JSON object combining all of the above
        -- ---------------------------------------------------------
        DECLARE @JsonOutput      NVARCHAR(MAX);
        DECLARE @StatusCode      INT = 200;
        DECLARE @StatusMessage   NVARCHAR(500) = 'OK';
        DECLARE @TotalSocieties  INT = 0;
        DECLARE @TotalCountries  INT = 0;
        DECLARE @FinalJson       NVARCHAR(MAX);
        -- ---------------------------------------------------------
        -- Call the scalar function to retrieve active societies
        -- and countries in JSON object format
        -- ---------------------------------------------------------
        SET @JsonOutput = dbo.fn_GetActiveSocietyNamesJSON();
        -- ---------------------------------------------------------
        -- Guard against NULL/empty result from the function
        -- ---------------------------------------------------------
        IF @JsonOutput IS NULL OR LTRIM(RTRIM(@JsonOutput)) = ''
            SET @JsonOutput = '{"TotalSocieties":0,"Societies":[],"TotalCountries":0,"Countries":[]}';
        -- ---------------------------------------------------------
        -- Extract counts directly from the function's JSON object
        -- properties, rather than counting top-level keys via
        -- OPENJSON (which previously caused TotalRecords = 4).
        -- ---------------------------------------------------------
        SET @TotalSocieties = ISNULL(TRY_CAST(JSON_VALUE(@JsonOutput, '$.TotalSocieties') AS INT), 0);
        SET @TotalCountries = ISNULL(TRY_CAST(JSON_VALUE(@JsonOutput, '$.TotalCountries') AS INT), 0);
        -- ---------------------------------------------------------
        -- If neither active societies nor active countries were
        -- found, use 404 Not Found instead of 200 OK. Adjust this
        -- condition if you want 404 only when BOTH are empty vs
        -- either one being empty.
        -- ---------------------------------------------------------
        IF @TotalSocieties = 0 AND @TotalCountries = 0
        BEGIN
            SET @StatusCode    = 404;
            SET @StatusMessage = 'No active societies or countries found';
        END
        -- ---------------------------------------------------------
        -- Build a single JSON object combining status info,
        -- total counts, and the societies/countries arrays.
        -- JSON_QUERY(@JsonOutput, '$.Societies') / '$.Countries'
        -- extracts each nested array as raw JSON (not escaped text).
        -- ---------------------------------------------------------
        SET @FinalJson = (
            SELECT 
                @StatusCode                              AS StatusCode,
                @StatusMessage                            AS StatusMessage,
                @TotalSocieties                           AS TotalSocieties,
                JSON_QUERY(@JsonOutput, '$.Societies')    AS ActiveSocieties,
                @TotalCountries                           AS TotalCountries,
                JSON_QUERY(@JsonOutput, '$.Countries')    AS ActiveCountries
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );
        -- ---------------------------------------------------------
        -- Return the single combined JSON object to the caller
        -- ---------------------------------------------------------
        SELECT @FinalJson AS Result;
    END TRY
    BEGIN CATCH
        -- ---------------------------------------------------------
        -- Error handling: build a single JSON object with a
        -- 500 Internal Server Error status so the calling
        -- application can handle failures gracefully without
        -- relying solely on exceptions.
        -- ---------------------------------------------------------
        DECLARE @ErrorMessage   NVARCHAR(4000) = ERROR_MESSAGE();
        DECLARE @ErrorSeverity  INT = ERROR_SEVERITY();
        DECLARE @ErrorState     INT = ERROR_STATE();
        DECLARE @ErrorJson      NVARCHAR(MAX);
        SET @ErrorJson = (
            SELECT 
                500               AS StatusCode,
                @ErrorMessage     AS StatusMessage,
                0                 AS TotalSocieties,
                JSON_QUERY('[]')  AS ActiveSocieties,
                0                 AS TotalCountries,
                JSON_QUERY('[]')  AS ActiveCountries
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );
        SELECT @ErrorJson AS Result;
        -- ---------------------------------------------------------
        -- Optionally rethrow so the error is also visible to
        -- application-level exception handling / logging.
        -- Comment this out if you only want the JSON result and
        -- don't want the caller to catch a SQL exception.
        -- ---------------------------------------------------------
        RAISERROR(@ErrorMessage, @ErrorSeverity, @ErrorState);
    END CATCH
END
GO
