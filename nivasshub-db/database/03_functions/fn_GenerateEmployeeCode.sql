/****** Object:  UserDefinedFunction [dbo].[fn_GenerateEmployeeCode]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE   FUNCTION [dbo].[fn_GenerateEmployeeCode] ()
RETURNS VARCHAR(20)
AS
BEGIN
    DECLARE @now DATETIME2(6) = SYSDATETIME();
    RETURN CAST(YEAR(@now) AS VARCHAR(4)) + '-'
         + RIGHT('0'      + CAST(DATEPART(SECOND, @now)      AS VARCHAR(2)), 2)   -- seconds, 2 digits
         + RIGHT('00000'  + CAST(DATEPART(MICROSECOND, @now) AS VARCHAR(6)), 6);  -- microseconds, 6 digits
END;
GO
