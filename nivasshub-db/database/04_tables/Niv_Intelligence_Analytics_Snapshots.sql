/****** Object:  Table [dbo].[Niv_Intelligence_Analytics_Snapshots]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Intelligence_Analytics_Snapshots](
	[analytics_snapshot_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[metric_name] [varchar](100) NOT NULL,
	[period_type] [varchar](20) NULL,
	[period_date] [datetime] NOT NULL,
	[metric_value] [numeric](14, 4) NULL,
	[dimensions_json] [nvarchar](max) NULL,
 CONSTRAINT [PK_Niv_Intelligence_Analytics_Snapshots] PRIMARY KEY CLUSTERED 
(
	[analytics_snapshot_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
