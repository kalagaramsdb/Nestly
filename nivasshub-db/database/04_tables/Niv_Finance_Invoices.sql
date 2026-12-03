/****** Object:  Table [dbo].[Niv_Finance_Invoices]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Finance_Invoices](
	[invoice_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[unit_id] [bigint] NOT NULL,
	[resident_id] [bigint] NOT NULL,
	[billing_cycle_id] [bigint] NOT NULL,
	[invoice_number] [varchar](50) NOT NULL,
	[invoice_date] [datetime] NOT NULL,
	[due_date] [datetime] NULL,
	[period_from] [datetime] NULL,
	[period_to] [datetime] NULL,
	[subtotal] [numeric](12, 2) NULL,
	[gst_amount] [numeric](12, 2) NULL,
	[late_fee] [numeric](12, 2) NULL,
	[total_amount] [numeric](12, 2) NULL,
	[status] [varchar](20) NULL,
	[generated_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Finance_Invoices] PRIMARY KEY CLUSTERED 
(
	[invoice_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
