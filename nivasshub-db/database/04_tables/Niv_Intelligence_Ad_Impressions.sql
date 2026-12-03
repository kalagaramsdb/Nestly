/****** Object:  Table [dbo].[Niv_Intelligence_Ad_Impressions]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Intelligence_Ad_Impressions](
	[ad_impression_id] [bigint] IDENTITY(1,1) NOT NULL,
	[campaign_id] [bigint] NOT NULL,
	[society_id] [bigint] NULL,
	[resident_id] [bigint] NULL,
	[shown_at] [datetime] NULL,
	[clicked] [varchar](20) NULL,
	[clicked_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Intelligence_Ad_Impressions] PRIMARY KEY CLUSTERED 
(
	[ad_impression_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
