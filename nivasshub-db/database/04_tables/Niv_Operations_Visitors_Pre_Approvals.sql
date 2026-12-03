/****** Object:  Table [dbo].[Niv_Operations_Visitors_Pre_Approvals]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Operations_Visitors_Pre_Approvals](
	[visitor_preapproved_id] [bigint] IDENTITY(1,1) NOT NULL,
	[resident_id] [bigint] NOT NULL,
	[visitor_name] [varchar](100) NULL,
	[visitor_mobile_country_code] [varchar](20) NULL,
	[visitor_mobile] [varchar](20) NULL,
	[cat_id] [bigint] NULL,
	[expected_date] [date] NULL,
	[validity_type] [varchar](20) NULL,
	[recurring_days] [varchar](50) NULL,
	[otp_code] [varchar](10) NULL,
	[qr_code_token] [varchar](255) NULL,
	[status] [varchar](20) NULL,
	[created_on] [datetime] NULL,
	[updated_on] [datetime] NULL,
	[expected_time] [time](7) NOT NULL,
 CONSTRAINT [PK_Niv_Operations_Visitors_Pre_Approvals] PRIMARY KEY CLUSTERED 
(
	[visitor_preapproved_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
