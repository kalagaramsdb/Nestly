/****** Object:  Table [dbo].[Niv_Integration_Configs]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Integration_Configs](
	[integration_config_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NULL,
	[integration_type] [varchar](50) NOT NULL,
	[config_json] [nvarchar](20) NULL,
	[is_live] [varchar](20) NULL,
	[is_active] [varchar](20) NULL,
	[last_tested_at] [datetime] NULL,
	[test_status] [varchar](20) NULL,
	[updated_by] [bigint] NULL,
	[updated_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Integration_Configs] PRIMARY KEY CLUSTERED 
(
	[integration_config_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
