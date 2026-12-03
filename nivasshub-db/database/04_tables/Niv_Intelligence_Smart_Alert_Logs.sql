/****** Object:  Table [dbo].[Niv_Intelligence_Smart_Alert_Logs]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Intelligence_Smart_Alert_Logs](
	[smart_alert_log_id] [bigint] IDENTITY(1,1) NOT NULL,
	[rule_id] [bigint] NOT NULL,
	[triggered_entity_id] [bigint] NULL,
	[triggered_at] [datetime] NULL,
	[notified_users] [nvarchar](max) NULL,
	[acknowledged_by] [varchar](500) NULL,
	[acknowledged_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Intelligence_Smart_Alert_Logs] PRIMARY KEY CLUSTERED 
(
	[smart_alert_log_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
