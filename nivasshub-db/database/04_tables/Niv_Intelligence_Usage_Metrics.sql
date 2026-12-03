/****** Object:  Table [dbo].[Niv_Intelligence_Usage_Metrics]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Intelligence_Usage_Metrics](
	[usage_metric_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[user_id] [varchar](500) NOT NULL,
	[module_name] [varchar](100) NULL,
	[action] [varchar](50) NULL,
	[device_type] [varchar](20) NULL,
	[app_version] [varchar](20) NULL,
	[event_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Intelligence_Usage_Metrics] PRIMARY KEY CLUSTERED 
(
	[usage_metric_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
