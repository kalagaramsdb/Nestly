/****** Object:  UserDefinedFunction [dbo].[fn_ValidateZipCodeByCountryCode]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- ============================================================================
-- Object   : dbo.fn_ValidateZipCodeByCountryCode
-- Purpose  : Validates a ZIP/postal code using a country calling code by
--            first resolving the calling code to an active country and then
--            delegating ZIP-code validation to dbo.fn_ValidateZipCode.
-- Author   : Venkata Ramana
-- Created date: 14/08/2026
--
-- Behavior :
--   - Accepts the country calling code as VARCHAR(20), matching the data type
--     of Niv_Country_List.country_calling_code and avoiding implicit
--     varchar-to-bigint conversions.
--   - Normalizes the calling code by trimming whitespace and removing the
--     "+" prefix from both the input and stored country calling code.
--   - Only considers countries whose status is 'A' (Active).
--   - Uses TOP (1) with a deterministic country_name ASC ordering when
--     multiple active countries share the same calling code.
--   - Trims leading/trailing whitespace from the supplied ZIP code before
--     validation.
--   - Returns 0 when the calling code is unknown, inactive, unsupported,
--     or when no ZIP code is supplied.
--   - Once the country is resolved, delegates the actual ZIP-code pattern
--     validation to dbo.fn_ValidateZipCode.
--
-- Bug Fixes :
--   #1 Country calling code parameter changed to VARCHAR(20) to match
--      Niv_Country_List.country_calling_code and prevent conversion errors
--      caused by values such as '+1' or '1-242'.
--
--   #2 Added TOP (1) with deterministic ORDER BY country_name ASC because
--      a calling code can be shared by multiple countries.
--
--   #4 Added status = 'A' filter so inactive/deprecated country records
--      cannot be selected.
--
--   #5 Trimmed the ZIP-code input before passing it to
--      dbo.fn_ValidateZipCode to prevent false validation failures caused
--      by leading or trailing whitespace.
--
-- Notes    :
--   - Calling-code normalization removes '+' wherever it occurs through
--     REPLACE before comparison.
--   - If a future canonical/primary-country flag is introduced, it can
--     replace the alphabetical fallback ordering.
-- ============================================================================
CREATE FUNCTION [dbo].[fn_ValidateZipCodeByCountryCode]
(
    @CountryCallingCode VARCHAR(20),   -- BUGFIX #1: matches Niv_Country_List.country_calling_code's
                                        -- actual VARCHAR type. Using BIGINT here previously forced
                                        -- an implicit varchar->bigint conversion on every row of the
                                        -- column, which THROWS if any stored value contains a "+"
                                        -- prefix or non-numeric characters (e.g. "+1", "1-242").
    @ZipCode            VARCHAR(20)
)
RETURNS BIT
AS
BEGIN
    DECLARE @CountryName VARCHAR(100);
    -- BUGFIX #2 (dedup/determinism): country_calling_code can map to
    -- MULTIPLE countries (e.g. "1" -> USA, Canada, Bahamas, Jamaica ...).
    -- Without TOP(1) + a deterministic ORDER BY, SQL Server's choice of
    -- row is undefined and could vary between executions.
    --
    -- BUGFIX #4 (status filter): only consider rows marked Active, so a
    -- deprecated/disabled country entry can't be matched.
    --
    -- Calling codes are also normalized (strip a leading "+") on both
    -- sides of the comparison in case the input or stored data includes it.
    SELECT TOP (1) @CountryName = country_name
    FROM dbo.Niv_Country_List
    WHERE LTRIM(RTRIM(REPLACE(country_calling_code, '+', '')))
              = LTRIM(RTRIM(REPLACE(@CountryCallingCode, '+', '')))
      AND status = 'A'          -- adjust literal to match actual status values in use
    ORDER BY
        -- Prefer an explicitly-flagged canonical country if such a column
        -- is added later (e.g. is_primary_calling_code BIT), otherwise
        -- fall back to alphabetical order purely for determinism:
        country_name ASC;
    -- BUGFIX #5: defensively trim the incoming zip code before validating,
    -- since trailing/leading whitespace would otherwise cause false
    -- negatives in fn_ValidateZipCode.
    SET @ZipCode = LTRIM(RTRIM(@ZipCode));
    IF @CountryName IS NULL
        RETURN 0;  -- Unknown / inactive / unsupported calling code
    IF @ZipCode IS NULL OR @ZipCode = ''
        RETURN 0;  -- No zip code supplied
    RETURN dbo.fn_ValidateZipCode(@CountryName, @ZipCode);
END
GO
