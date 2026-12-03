/****** Object:  Table [dbo].[Niv_Finance_Bank_Reconciliation]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Finance_Bank_Reconciliation](
	[bank_reconciliation_id] [bigint] IDENTITY(1,1) NOT NULL,
	[bank_account_id] [bigint] NOT NULL,
	[statement_date] [date] NOT NULL,
	[statement_balance] [numeric](14, 2) NULL,
	[ledger_balance] [numeric](14, 2) NULL,
	[reconciled] [varchar](20) NULL,
	[reconciled_by] [varchar](500) NULL,
	[reconciled_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Finance_Bank_Reconciliation] PRIMARY KEY CLUSTERED 
(
	[bank_reconciliation_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
