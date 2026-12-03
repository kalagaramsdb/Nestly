/****** Object:  Table [dbo].[Niv_Finance_Late_Fee_Rules]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Finance_Late_Fee_Rules](
	[late_fee_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[grace_period_days] [int] NULL,
	[fee_type] [varchar](20) NULL,
	[fee_value] [numeric](10, 2) NULL,
	[max_fee_cap] [numeric](10, 2) NULL,
 CONSTRAINT [PK_Niv_Finance_Late_Fee_Rules] PRIMARY KEY CLUSTERED 
(
	[late_fee_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
