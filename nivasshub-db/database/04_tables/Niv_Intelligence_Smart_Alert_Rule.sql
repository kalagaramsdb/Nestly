/****** Object:  Table [dbo].[Niv_Intelligence_Smart_Alert_Rule]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Intelligence_Smart_Alert_Rule](
	[smart_alert_rule_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[rule_name] [varchar](100) NOT NULL,
	[trigger_condition_json] [nvarchar](max) NULL,
	[alert_channels] [nvarchar](max) NULL,
	[recipient_roles] [nvarchar](max) NULL,
	[is_active] [varchar](20) NULL,
 CONSTRAINT [PK_Niv_Intelligence_Smart_Alert_Rule] PRIMARY KEY CLUSTERED 
(
	[smart_alert_rule_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
