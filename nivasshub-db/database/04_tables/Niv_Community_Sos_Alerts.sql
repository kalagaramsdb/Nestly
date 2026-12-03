/****** Object:  Table [dbo].[Niv_Community_Sos_Alerts]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Community_Sos_Alerts](
	[alert_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[resident_id] [bigint] NULL,
	[unit_id] [bigint] NOT NULL,
	[alert_type] [varchar](20) NULL,
	[location_lat] [numeric](10, 6) NULL,
	[location_lng] [numeric](10, 6) NULL,
	[triggered_at] [datetime] NULL,
	[status] [varchar](20) NULL,
	[resolved_by] [bigint] NULL,
	[resolved_at] [datetime] NULL,
	[response_notes] [text] NULL,
 CONSTRAINT [PK_Niv_Community_Sos_Alerts] PRIMARY KEY CLUSTERED 
(
	[alert_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
