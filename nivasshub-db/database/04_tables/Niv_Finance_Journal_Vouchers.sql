/****** Object:  Table [dbo].[Niv_Finance_Journal_Vouchers]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Finance_Journal_Vouchers](
	[journal_vouchers_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[voucher_date] [date] NOT NULL,
	[voucher_type] [varchar](20) NULL,
	[narration] [text] NULL,
	[total_amount] [numeric](14, 2) NULL,
	[created_by] [varchar](500) NULL,
	[approved_by] [varchar](500) NULL,
	[status] [varchar](20) NULL,
 CONSTRAINT [PK_Niv_Finance_Journal_Vouchers] PRIMARY KEY CLUSTERED 
(
	[journal_vouchers_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
