/****** Object:  Table [dbo].[Niv_Finance_Advance_Payments]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Finance_Advance_Payments](
	[advance_payment_id] [bigint] IDENTITY(1,1) NOT NULL,
	[resident_id] [bigint] NOT NULL,
	[unit_id] [bigint] NOT NULL,
	[amount] [numeric](12, 2) NULL,
	[balance_remaining] [numeric](12, 2) NULL,
	[received_date] [datetime] NULL,
	[adjusted_against_invoice_ids] [text] NULL,
 CONSTRAINT [PK_Niv_Finance_Advance_Payments] PRIMARY KEY CLUSTERED 
(
	[advance_payment_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
