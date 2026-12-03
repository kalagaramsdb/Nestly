/****** Object:  Table [dbo].[Niv_Finance_Ledger_Entries]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Finance_Ledger_Entries](
	[ledger_entries_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[account_id] [bigint] NOT NULL,
	[transaction_date] [date] NOT NULL,
	[reference_type] [varchar](30) NULL,
	[reference_id] [bigint] NULL,
	[debit_amount] [numeric](12, 2) NULL,
	[credit_amount] [numeric](12, 2) NULL,
	[narration] [text] NULL,
	[created_by] [varchar](500) NULL,
	[created_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Finance_Ledger_Entries] PRIMARY KEY CLUSTERED 
(
	[ledger_entries_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
