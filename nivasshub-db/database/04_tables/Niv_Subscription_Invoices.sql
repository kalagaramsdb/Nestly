/****** Object:  Table [dbo].[Niv_Subscription_Invoices]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Subscription_Invoices](
	[subscription_invoice_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[subscription_id] [bigint] NOT NULL,
	[invoice_number] [varchar](50) NOT NULL,
	[period_from] [datetime] NULL,
	[period_to] [datetime] NULL,
	[amount] [numeric](12, 2) NOT NULL,
	[gst_amount] [numeric](12, 2) NULL,
	[status] [varchar](20) NULL,
	[paid_at] [datetime] NULL,
	[gateway_txn_id] [varchar](100) NULL,
	[invoice_url] [text] NULL,
	[created_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Subscription_Invoices] PRIMARY KEY CLUSTERED 
(
	[subscription_invoice_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY],
 CONSTRAINT [UQ_Niv_Subscription_Invoices_InvoiceNumber] UNIQUE NONCLUSTERED 
(
	[invoice_number] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY],
 CONSTRAINT [UQ_Niv_Subscription_Invoices_Sub_Period] UNIQUE NONCLUSTERED 
(
	[subscription_id] ASC,
	[period_from] ASC,
	[period_to] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
