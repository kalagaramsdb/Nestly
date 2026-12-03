/****** Object:  Table [dbo].[Niv_Finance_Invoice_Line_Items]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Finance_Invoice_Line_Items](
	[invoice_items_id] [bigint] IDENTITY(1,1) NOT NULL,
	[invoice_id] [bigint] NOT NULL,
	[charge_head_id] [bigint] NULL,
	[description] [varchar](200) NULL,
	[quantity] [numeric](10, 2) NULL,
	[rate] [numeric](12, 2) NULL,
	[amount] [numeric](12, 2) NULL,
	[gst_percent] [numeric](5, 2) NULL,
	[gst_amount] [numeric](12, 2) NULL,
 CONSTRAINT [PK_Niv_Finance_Invoice_Line_Items] PRIMARY KEY CLUSTERED 
(
	[invoice_items_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
