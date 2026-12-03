/****** Object:  View [dbo].[vw_NIV_Random]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- 1. Helper view (supplies random numbers to the function)
CREATE VIEW [dbo].[vw_NIV_Random]
AS
SELECT ABS(CHECKSUM(NEWID())) % 1000000 AS part1,
       ABS(CHECKSUM(NEWID())) % 1000000 AS part2;
GO
SET ANSI_PADDING ON
GO
