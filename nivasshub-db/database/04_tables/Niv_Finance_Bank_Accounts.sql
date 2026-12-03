/****** Object:  Table [dbo].[Niv_Finance_Bank_Accounts]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Finance_Bank_Accounts](
	[bank_accounts_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[bank_name] [varchar](100) NULL,
	[account_number] [varchar](30) NULL,
	[ifsc] [varchar](15) NULL,
	[account_type] [varchar](20) NULL,
	[current_balance] [numeric](14, 2) NULL,
 CONSTRAINT [PK_Niv_Finance_Bank_Accounts] PRIMARY KEY CLUSTERED 
(
	[bank_accounts_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
