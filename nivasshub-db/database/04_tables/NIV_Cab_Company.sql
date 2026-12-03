/****** Object:  Table [dbo].[NIV_Cab_Company]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[NIV_Cab_Company](
	[cab_company_id] [bigint] IDENTITY(1,1) NOT NULL,
	[company_name] [varchar](250) NULL,
	[icon_image] [varchar](max) NULL,
	[status] [char](5) NULL,
	[updated_by] [bigint] NULL,
	[updated_on] [datetime] NULL,
 CONSTRAINT [PK_NIV_Cab_Company] PRIMARY KEY CLUSTERED 
(
	[cab_company_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
