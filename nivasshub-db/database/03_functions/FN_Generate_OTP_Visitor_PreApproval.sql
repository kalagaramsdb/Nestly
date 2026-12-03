/****** Object:  UserDefinedFunction [dbo].[FN_Generate_OTP_Visitor_PreApproval]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE   FUNCTION [dbo].[FN_Generate_OTP_Visitor_PreApproval] ()
RETURNS CHAR(6)
AS
BEGIN
    DECLARE @Now DATETIME2(6) = SYSDATETIME();
    RETURN RIGHT('00' + CAST(ABS(CHECKSUM(@Now, @@SPID, 1)) % 100 AS VARCHAR(2)), 2)   -- random 2 digits
         + RIGHT('00' + CAST(DATEPART(MICROSECOND, @Now) % 100 AS VARCHAR(2)), 2)      -- microseconds
         + RIGHT('00' + CAST(ABS(CHECKSUM(@Now, @@SPID, 2)) % 100 AS VARCHAR(2)), 2);  -- random 2 digits
END
GO
