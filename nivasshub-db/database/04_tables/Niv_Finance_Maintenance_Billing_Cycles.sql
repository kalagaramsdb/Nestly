/****** Object:  Table [dbo].[Niv_Finance_Maintenance_Billing_Cycles]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Finance_Maintenance_Billing_Cycles](
	[maintenance_billing_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[frequency] [varchar](20) NULL,
	[due_day] [int] NULL,
	[late_fee_applicable_after_days] [int] NULL,
 CONSTRAINT [PK_Niv_Finance_Maintenance_Billing_Cycles] PRIMARY KEY CLUSTERED 
(
	[maintenance_billing_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
