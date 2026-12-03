/****** Object:  Table [dbo].[NIV_Domestic_Help_Company]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[NIV_Domestic_Help_Company](
	[Domestic_Help_Company_ID] [bigint] IDENTITY(1,1) NOT NULL,
	[Company_Name] [varchar](500) NULL,
	[icon_image] [varchar](max) NULL,
	[status] [char](5) NULL,
	[updated_by] [bigint] NULL,
	[updated_on] [datetime] NULL
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
