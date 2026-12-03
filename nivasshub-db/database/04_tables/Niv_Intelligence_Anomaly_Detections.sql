/****** Object:  Table [dbo].[Niv_Intelligence_Anomaly_Detections]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Intelligence_Anomaly_Detections](
	[anomaly_detection_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[anomaly_type] [varchar](50) NULL,
	[related_entity_type] [varchar](50) NULL,
	[related_entity_id] [bigint] NULL,
	[severity] [varchar](10) NULL,
	[description] [text] NULL,
	[detected_at] [datetime] NULL,
	[status] [varchar](20) NULL,
	[reviewed_by] [varchar](500) NULL,
 CONSTRAINT [PK_Niv_Intelligence_Anomaly_Detections] PRIMARY KEY CLUSTERED 
(
	[anomaly_detection_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
