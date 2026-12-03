/****** Object:  Table [dbo].[Niv_Subscription_Plans]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Subscription_Plans](
	[subscription_plan_id] [bigint] IDENTITY(1,1) NOT NULL,
	[name] [varchar](50) NOT NULL,
	[max_units] [int] NULL,
	[monthly_price] [numeric](10, 2) NULL,
	[annual_price] [numeric](10, 2) NULL,
	[features_json] [json] NULL,
	[is_active] [varchar](20) NULL,
	[created_at] [datetime] NULL,
	[validity_days] [varchar](30) NULL,
	[updated_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Subscription_Plans] PRIMARY KEY CLUSTERED 
(
	[subscription_plan_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
