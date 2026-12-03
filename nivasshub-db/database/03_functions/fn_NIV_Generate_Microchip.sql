/****** Object:  UserDefinedFunction [dbo].[fn_NIV_Generate_Microchip]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- 2. Function: returns a 15-digit microchip number
CREATE FUNCTION [dbo].[fn_NIV_Generate_Microchip] (@country_code CHAR(3))
RETURNS VARCHAR(15)
AS
BEGIN
    DECLARE @chip VARCHAR(15);
    SELECT @chip = @country_code
                 + RIGHT('000000' + CAST(part1 AS VARCHAR(6)), 6)
                 + RIGHT('000000' + CAST(part2 AS VARCHAR(6)), 6)
    FROM dbo.vw_NIV_Random;
    RETURN @chip;
END
GO
