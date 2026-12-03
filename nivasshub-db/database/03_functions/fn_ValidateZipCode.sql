/****** Object:  UserDefinedFunction [dbo].[fn_ValidateZipCode]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- ============================================================================
-- Object   : dbo.fn_ValidateZipCode
-- Purpose  : Validates a postal/ZIP code against the country-specific
--            patterns configured in dbo.Country_ZipPattern.
-- Author   : Venkata Ramana
-- Created date: 14/08/2026
--
-- Behavior :
--   - Trims leading/trailing spaces and converts the supplied ZIP code
--     to uppercase before validation.
--   - If the country has no configured ZIP/postal-code rules, the value
--     is considered valid and the function returns 1.
--   - If the country has configured rules but no ZIP code is supplied,
--     the value is considered invalid and the function returns 0.
--   - If the supplied ZIP code matches any configured zip_pattern for
--     the country, the function returns 1; otherwise it returns 0.
--
-- Notes    :
--   Country matching is performed using country_name.
--   ZIP/postal-code patterns are validated using SQL Server LIKE syntax.
-- ============================================================================
CREATE FUNCTION [dbo].[fn_ValidateZipCode]
(
    @CountryName VARCHAR(100),
    @ZipCode     VARCHAR(20)
)
RETURNS BIT
AS
BEGIN
    DECLARE @IsValid   BIT = 0;
    DECLARE @HasRules  BIT = 0;
    DECLARE @Clean     VARCHAR(20) = UPPER(LTRIM(RTRIM(ISNULL(@ZipCode, ''))));
    IF EXISTS (SELECT 1 FROM dbo.Country_ZipPattern WHERE country_name = @CountryName)
        SET @HasRules = 1;
    -- Country has no defined postal-code system -> nothing to validate.
    IF @HasRules = 0
        RETURN 1;
    -- Country has rules but no value supplied -> invalid.
    IF @Clean = ''
        RETURN 0;
    IF EXISTS
    (
        SELECT 1
        FROM dbo.Country_ZipPattern
        WHERE country_name = @CountryName
          AND @Clean LIKE zip_pattern
    )
        SET @IsValid = 1;
    RETURN @IsValid;
END
GO
