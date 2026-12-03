/****** Object:  Table [dbo].[Niv_Province_List]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Province_List](
	[province_id] [bigint] IDENTITY(1,1) NOT NULL,
	[province_name] [varchar](150) NULL,
	[country_name] [varchar](500) NULL,
	[country_id] [bigint] NULL,
	[status] [varchar](10) NULL,
 CONSTRAINT [PK_Niv_Province_List] PRIMARY KEY CLUSTERED 
(
	[province_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
