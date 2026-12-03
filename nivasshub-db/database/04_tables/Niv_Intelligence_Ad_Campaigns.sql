/****** Object:  Table [dbo].[Niv_Intelligence_Ad_Campaigns]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Intelligence_Ad_Campaigns](
	[ad_campaign_id] [bigint] IDENTITY(1,1) NOT NULL,
	[advertiser_name] [varchar](150) NULL,
	[campaign_type] [varchar](20) NULL,
	[target_societies] [nvarchar](500) NULL,
	[start_date] [datetime] NULL,
	[end_date] [datetime] NULL,
	[budget] [numeric](12, 2) NULL,
	[status] [varchar](20) NULL,
 CONSTRAINT [PK_Niv_Intelligence_Ad_Campaigns] PRIMARY KEY CLUSTERED 
(
	[ad_campaign_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
