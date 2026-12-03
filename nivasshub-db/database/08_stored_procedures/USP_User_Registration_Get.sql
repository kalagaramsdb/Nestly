/****** Object:  StoredProcedure [dbo].[USP_User_Registration_Get]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:           Venkata Ramana
-- Create date:      2026-09-02
-- Modified by:      Venkata Ramana
-- Modified date:    2026-09-03
-- Description:      Wraps dbo.fn_GetCountriesStatesSocieties_JSON() and returns
--                    a standard API-style JSON envelope containing the active
--                    country list, the raw societies/roles payloads passed
--                    through from the function, a status code, a status
--                    message, and the total number of active countries.
--                    ** NAMING MISMATCH - PLEASE CONFIRM **
--                    This procedure is named USP_User_Registration_Get, takes
--                    no parameters, and its body fetches Country/State/Society/
--                    Role data - it does not read or return any user-registration
--                    data. Left the name and signature unchanged since renaming
--                    could break existing callers, but this almost certainly
--                    needs to be renamed (e.g. USP_ActiveCountries_Get) or the
--                    body needs to be replaced with actual user-registration
--                    logic. Please confirm intent.
-- Returns:          Result NVARCHAR(MAX) - single JSON object:
--                    {
--                      "StatusCode": 200 | 404 | 500,
--                      "StatusMessage": "<text>",
--                      "TotalCountries": <int>,
--                      "ActiveCountries": [ { "country_code", "country_calling_code",
--                                             "country_name", "States": [...] }, ... ],
--                      "Societies": [ { "soc_id", "Society_Name", "city",
--                                       "state", "country" }, ... ] | null,
--                      "TotalSocieties": <int>,
--                      "Roles": [ { "role_id", "name", "description" }, ... ] | null
--                    }
--                    NOTE: StatusCode/StatusMessage/TotalCountries continue to
--                    reflect the ActiveCountries list only, unchanged from the
--                    prior version - a society/role table with zero current
--                    rows is not treated as an error condition for this
--                    procedure. Societies and Roles are passed through as-is
--                    from the function: each is explicit JSON null when its
--                    underlying result set is empty, and an array otherwise.
--                    Consumers should treat null the same as an empty result
--                    set for both fields.
-- =============================================
-- Change Log
-- =============================================
-- Date          Author              Description
-- ----------    ----------------    -----------------------------------------
-- 2026-09-02    Venkata Ramana      Initial version
-- 2026-09-02    Venkata Ramana     - BUG: TotalCountries was computed with
--                                     OPENJSON(@JsonOutput) directly. The
--                                     function returns a JSON OBJECT
--                                     ({Countries, Societies, TotalSocieties}),
--                                     so this counted 3 top-level properties,
--                                     not the number of countries. Fixed with
--                                     OPENJSON(@JsonOutput, '$.Countries').
--                                   - BUG: fallback default was '[]' (an array)
--                                     when the real payload shape is an object.
--                                     Fixed to a matching empty-object default
--                                     so downstream OPENJSON/JSON_QUERY calls
--                                     don't break.
--                                   - BUG: ActiveCountries wrapped the ENTIRE
--                                     function payload (Countries + Societies +
--                                     TotalSocieties), not just the countries,
--                                     despite the field name. Fixed to
--                                     JSON_QUERY(@JsonOutput, '$.Countries').
--                                   - Added TRY/CATCH with a sanitized 500
--                                     response; raw ERROR_MESSAGE() is not
--                                     exposed to the caller.
--                                   - Added a defensive transaction: only
--                                     opened if none is already active
--                                     (@@TRANCOUNT = 0) and only committed /
--                                     rolled back if this procedure opened it,
--                                     so it is safe to call standalone or from
--                                     inside a caller's own transaction. Note:
--                                     this procedure only reads data - there is
--                                     no DML to make atomic, so the transaction
--                                     is defensive/consistency-of-read only,
--                                     not required for correctness.
--                                   - Added SET XACT_ABORT ON so any error
--                                     inside the transaction guarantees a full
--                                     rollback instead of leaving an orphaned
--                                     transaction open.
--                                   - Added dbo. schema qualification on the
--                                     procedure name.
--                                   - HTTP-style status codes: 200 success,
--                                     404 no active countries, 500 unhandled
--                                     error.
--                                   - Added statement terminators, consistent
--                                     indentation.
--                                   - Corrected misspellings in comments.
-- 2026-09-03    Venkata Ramana      - REGRESSION FIX: the previous change
--                                     wrapped JSON_QUERY(@JsonOutput,
--                                     '$.Societies' / '$.Roles') in a CASE
--                                     expression (via intermediate
--                                     variables) to make the "null when
--                                     empty" behavior explicit. That broke
--                                     FOR JSON's raw-JSON detection: FOR JSON
--                                     only recognizes a DIRECT, unwrapped
--                                     JSON_QUERY(...) call as "already valid
--                                     JSON - embed verbatim". Once wrapped in
--                                     CASE, the result was treated as a plain
--                                     string and came back double-encoded,
--                                     e.g. "Roles": "[{\"role_id\":6,...}]"
--                                     instead of a real nested array. Reverted
--                                     to calling JSON_QUERY(@JsonOutput, path)
--                                     directly in the column list for both
--                                     Societies and Roles - JSON_QUERY already
--                                     returns SQL NULL on its own when the
--                                     source is JSON null, so INCLUDE_NULL_VALUES
--                                     still renders null correctly with no
--                                     extra CASE needed
-- 2026-09-03    Venkata Ramana      - BUG: TotalSocieties was read with
--                                     JSON_VALUE, which always returns text.
--                                     That serialized the value into the
--                                     final envelope as the STRING "0" (or
--                                     "3", etc.) instead of a JSON number.
--                                     Fixed by casting the JSON_VALUE result
--                                     to INT before it goes into the outer
--                                     FOR JSON PATH.
--                                   - Societies/Roles are now defended with
--                                     an explicit CASE (NULL when
--                                     JSON_QUERY returns NULL, the value
--                                     unchanged otherwise) instead of relying
--                                     only on JSON_QUERY's implicit NULL
--                                     pass-through, so the "null means empty"
--                                     contract is visible in the procedure's
--                                     own code, not just inherited silently
--                                     from the function
-- 2026-09-03    Venkata Ramana      - Synced with the updated
--                                     fn_GetCountriesStatesSocieties_JSON,
--                                     which now also returns a "Roles" array
--                                     (dbo.Niv_Roles, active + user-facing).
--                                     Added "Societies", "TotalSocieties", and
--                                     "Roles" to the envelope, passed through
--                                     from the function via JSON_QUERY, so
--                                     callers of this procedure get the full
--                                     payload instead of only the country list
--                                   - Added INCLUDE_NULL_VALUES to the outer
--                                     FOR JSON PATH (success path) so
--                                     "Societies" and "Roles" are always
--                                     present as keys: explicit JSON null when
--                                     the function returned null for either,
--                                     instead of the key being silently
--                                     dropped (default FOR JSON behavior omits
--                                     NULL columns)
--                                   - Updated the empty-payload fallback
--                                     default (used when the function returns
--                                     NULL/blank) to include "Societies":null,
--                                     "TotalSocieties":0, "Roles":null so it
--                                     matches the current function shape and
--                                     downstream JSON_QUERY calls don't break
--                                   - Updated the CATCH-block error envelope to
--                                     also include "Societies":null,
--                                     "TotalSocieties":0, "Roles":null so the
--                                     500 response has the same shape as a
--                                     successful response, just with empty/
--                                     null data
--                                   - StatusCode/StatusMessage/TotalCountries
--                                     semantics are unchanged: they still key
--                                     off ActiveCountries only, not Societies
--                                     or Roles
-- =============================================
CREATE PROCEDURE [dbo].[USP_User_Registration_Get]
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @JsonOutput     NVARCHAR(MAX);
    DECLARE @StatusCode     INT           = 200;
    DECLARE @StatusMessage  NVARCHAR(500) = N'Country list fetched successfully';
    DECLARE @TotalCountries INT           = 0;
    DECLARE @FinalJson      NVARCHAR(MAX);
    DECLARE @TranStarted    BIT           = 0;
    BEGIN TRY
        IF @@TRANCOUNT = 0
        BEGIN
            BEGIN TRANSACTION;
            SET @TranStarted = 1;
        END;
        SET @JsonOutput = dbo.fn_GetCountriesStatesSocieties_JSON();
        IF @JsonOutput IS NULL OR LTRIM(RTRIM(@JsonOutput)) = ''
            SET @JsonOutput = N'{"Countries":[],"Societies":null,"TotalSocieties":0,"Roles":null}';
        SELECT @TotalCountries = COUNT(*)
        FROM OPENJSON(@JsonOutput, '$.Countries');
        IF @TotalCountries = 0
        BEGIN
            SET @StatusCode    = 404;
            SET @StatusMessage = N'No active countries found';
        END;
        SET @FinalJson = (
            SELECT
                @StatusCode                                    AS StatusCode,
                @StatusMessage                                 AS StatusMessage,
                @TotalCountries                                AS TotalCountries,
                JSON_QUERY(@JsonOutput, '$.Countries')         AS ActiveCountries,
                -- JSON_QUERY must be called directly here (not wrapped in a
                -- variable/CASE) - that direct call is what tells FOR JSON to
                -- embed the value as raw JSON instead of an escaped string.
                -- It naturally returns SQL NULL when the source is JSON null,
                -- which INCLUDE_NULL_VALUES then renders as JSON null.
                JSON_QUERY(@JsonOutput, '$.Societies')         AS Societies,
                ISNULL(TRY_CAST(JSON_VALUE(@JsonOutput, '$.TotalSocieties') AS INT), 0) AS TotalSocieties,
                JSON_QUERY(@JsonOutput, '$.Roles')             AS Roles
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
        IF @TranStarted = 1
            COMMIT TRANSACTION;
        SELECT @FinalJson AS Result;
    END TRY
    BEGIN CATCH
        IF @TranStarted = 1 AND @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        DECLARE @ErrJson NVARCHAR(MAX);
        -- Do not surface ERROR_MESSAGE() to the caller directly; log it via
        -- your standard error-logging mechanism (table/Extended Events/etc.)
        -- before returning the sanitized response below.
        SET @ErrJson = (
            SELECT
                500                                                      AS StatusCode,
                N'An error occurred while fetching the country list.'    AS StatusMessage,
                0                                                        AS TotalCountries,
                JSON_QUERY('[]')                                         AS ActiveCountries,
                CAST(NULL AS NVARCHAR(MAX))                              AS Societies,
                0                                                        AS TotalSocieties,
                CAST(NULL AS NVARCHAR(MAX))                              AS Roles
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
        SELECT @ErrJson AS Result;
    END CATCH;
END;
GO
