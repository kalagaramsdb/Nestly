/****** Object:  Table [dbo].[Niv_Society_Subscriptions]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Society_Subscriptions](
	[society_subscription_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[plan_id] [bigint] NOT NULL,
	[billing_cycle] [varchar](20) NULL,
	[start_date] [datetime] NOT NULL,
	[end_date] [datetime] NULL,
	[trial_end_date] [datetime] NULL,
	[status] [varchar](20) NULL,
	[auto_renew] [varchar](20) NULL,
	[created_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Society_Subscriptions] PRIMARY KEY CLUSTERED 
(
	[society_subscription_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
