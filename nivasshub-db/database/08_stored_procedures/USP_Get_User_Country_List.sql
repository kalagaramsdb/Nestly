/****** Object:  StoredProcedure [dbo].[USP_Get_User_Country_List]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Himasaiteja Tummala
-- Created:      Venkata Ramana
-- Create date:  2026-08-26
-- Modified by:  Himasaiteja Tummala
-- Modified date: 2026-08-27
-- Description:  Wraps dbo.UFN_Get_Country_List_JSON() in a standard JSON
--               response envelope (StatusCode/StatusMessage/TotalCountries/
--               ActiveCountries), with error handling for the caller.
--
-- Returns:      A single-row, single-column JSON result set with the shape:
--               {
--                   "StatusCode": 200,
--                   "StatusMessage": "OK",
--                   "TotalCountries": 198,
--                   "ActiveCountries": [
--                       { "callingCode": "+91", "countryName": "India", "shortCode": "IN" },
--                       ...
--                   ]
--               }
--
-- Change Log:
-- -----------------------------------------------------------------------
-- Date          Author              Description
-- -----------------------------------------------------------------------
-- 2026-08-26    Venkata Ramana      Initial version.
-- 2026-08-26    Venkata Ramana      BUG FIX: UFN_Get_Country_List_JSON()
--                                   returns a plain JSON array, not an
--                                   object with TotalCountries/Countries
--                                   keys. The original JSON_VALUE(...,
--                                   '$.TotalCountries') and JSON_QUERY(...,
--                                   '$.Countries') paths did not exist in
--                                   the function's output, so TotalCountries
--                                   always evaluated to 0 and the procedure
--                                   always returned 404, regardless of
--                                   actual data. Replaced with OPENJSON to
--                                   correctly count array elements, and
--                                   used the array directly for
--                                   ActiveCountries.
--                                   Removed unrelated Societies/
--                                   TotalSocieties fallback JSON (leftover
--                                   from an unrelated procedure).
--                                   Fixed indentation throughout.
-- 2026-08-27    Himasaiteja Tummala BUG FIX: Removed RAISERROR from the
--                                   CATCH block. node-mssql/Tedious treats
--                                   a raised error (severity >= 11) as an
--                                   error event on the request and rejects
--                                   the calling promise, discarding the
--                                   already-returned Result recordset. This
--                                   caused the NestJS backend to always see
--                                   a generic 500 exception instead of the
--                                   structured @ErrorJson envelope, even
--                                   though the procedure itself ran fine in
--                                   SSMS. The error is now only surfaced via
--                                   the JSON Result column; callers should
--                                   inspect StatusCode/StatusMessage in the
--                                   returned JSON instead of relying on a
--                                   thrown SQL exception.
-- =============================================
CREATE PROCEDURE [dbo].[USP_Get_User_Country_List]
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        DECLARE @JsonOutput     NVARCHAR(MAX);
        DECLARE @StatusCode     INT           = 200;
        DECLARE @StatusMessage  NVARCHAR(500) = 'Country list fetched successfully';
        DECLARE @TotalCountries INT           = 0;
        DECLARE @FinalJson      NVARCHAR(MAX);
        SET @JsonOutput = dbo.UFN_Get_Country_List_JSON();
        IF @JsonOutput IS NULL OR LTRIM(RTRIM(@JsonOutput)) = ''
            SET @JsonOutput = '[]';
        -- Count elements in the JSON array returned by the function
        SELECT @TotalCountries = COUNT(*)
        FROM OPENJSON(@JsonOutput);
        IF @TotalCountries = 0
        BEGIN
            SET @StatusCode    = 404;
            SET @StatusMessage = 'No active countries found';
        END
        SET @FinalJson = (
            SELECT
                @StatusCode                    AS StatusCode,
                @StatusMessage                 AS StatusMessage,
                @TotalCountries                AS TotalCountries,
                JSON_QUERY(@JsonOutput)         AS ActiveCountries
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );
        SELECT @FinalJson AS Result;
    END TRY
    BEGIN CATCH
        -- ---------------------------------------------------------
        -- Error handling: build a single JSON object with a
        -- 500 Internal Server Error status so the calling
        -- application can handle failures gracefully.
        --
        -- NOTE: Intentionally NOT re-raising via RAISERROR here.
        -- node-mssql/Tedious rejects the calling promise on any
        -- raised error, which discards this Result recordset and
        -- surfaces a generic driver-level exception to the app
        -- instead of this JSON envelope. If you need server-side
        -- visibility into failures, log to an error table below
        -- rather than re-throwing.
        -- ---------------------------------------------------------
        DECLARE @ErrorMessage  NVARCHAR(4000) = ERROR_MESSAGE();
        DECLARE @ErrorJson     NVARCHAR(MAX);
        -- Optional: log the error server-side instead of re-throwing.
        -- INSERT INTO dbo.ErrorLog (ProcedureName, ErrorMessage, CreatedDate)
        -- VALUES ('USP_Get_User_Country_List', @ErrorMessage, GETDATE());
        SET @ErrorJson = (
            SELECT
                500              AS StatusCode,
                @ErrorMessage    AS StatusMessage,
                0                AS TotalCountries,
                JSON_QUERY('[]') AS ActiveCountries
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );
        SELECT @ErrorJson AS Result;
    END CATCH
END
GO
