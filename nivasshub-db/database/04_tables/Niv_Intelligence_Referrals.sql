/****** Object:  Table [dbo].[Niv_Intelligence_Referrals]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Intelligence_Referrals](
	[referral_id] [bigint] IDENTITY(1,1) NOT NULL,
	[referrer_resident_id] [bigint] NOT NULL,
	[referrer_society_id] [bigint] NOT NULL,
	[referred_society_lead_id] [bigint] NOT NULL,
	[referred_resident_id] [bigint] NOT NULL,
	[referral_code] [varchar](30) NULL,
	[reward_type] [varchar](30) NULL,
	[reward_amount] [numeric](10, 2) NULL,
	[reward_status] [varchar](20) NULL,
	[created_at] [datetime] NULL,
	[redeemed_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Intelligence_Referrals] PRIMARY KEY CLUSTERED 
(
	[referral_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
