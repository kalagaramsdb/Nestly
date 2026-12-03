/****** Object:  Table [dbo].[Niv_Finance_Budgets]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Finance_Budgets](
	[budgets_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[financial_year] [varchar](10) NOT NULL,
	[category_id] [bigint] NULL,
	[budgeted_amount] [numeric](12, 2) NULL,
	[actual_amount] [numeric](12, 2) NULL,
 CONSTRAINT [PK_Niv_Finance_Budgets] PRIMARY KEY CLUSTERED 
(
	[budgets_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
