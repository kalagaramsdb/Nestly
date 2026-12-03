/****** Object:  Table [dbo].[Niv_Finance_Expenses]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Finance_Expenses](
	[expenses_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[category_id] [bigint] NULL,
	[vendor_id] [bigint] NULL,
	[expense_date] [date] NOT NULL,
	[amount] [numeric](12, 2) NOT NULL,
	[gst_amount] [numeric](12, 2) NULL,
	[invoice_number] [varchar](50) NULL,
	[invoice_file_url] [text] NULL,
	[payment_mode] [varchar](20) NULL,
	[approved_by] [varchar](500) NULL,
	[status] [varchar](20) NULL,
	[notes] [text] NULL,
 CONSTRAINT [PK_Niv_Finance_Expenses] PRIMARY KEY CLUSTERED 
(
	[expenses_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
