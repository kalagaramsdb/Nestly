/****** Object:  Table [dbo].[Niv_Finance_Payments]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Finance_Payments](
	[payment_id] [bigint] IDENTITY(1,1) NOT NULL,
	[invoice_id] [bigint] NULL,
	[resident_id] [bigint] NULL,
	[unit_id] [bigint] NULL,
	[amount] [numeric](12, 2) NOT NULL,
	[payment_method] [varchar](20) NULL,
	[gateway_name] [varchar](20) NULL,
	[gateway_txn_id] [varchar](20) NULL,
	[payment_date] [datetime] NULL,
	[status] [varchar](20) NULL,
	[receipt_number] [varchar](20) NULL,
	[receipt_url] [text] NULL,
 CONSTRAINT [PK_Niv_Finance_Payments] PRIMARY KEY CLUSTERED 
(
	[payment_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
