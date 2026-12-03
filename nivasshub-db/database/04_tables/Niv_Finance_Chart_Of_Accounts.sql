/****** Object:  Table [dbo].[Niv_Finance_Chart_Of_Accounts]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Finance_Chart_Of_Accounts](
	[account_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[account_code] [varchar](20) NOT NULL,
	[account_name] [varchar](150) NOT NULL,
	[account_type] [varchar](150) NULL,
	[parent_account_id] [bigint] NULL,
 CONSTRAINT [PK_Niv_Finance_Chart_Of_Accounts] PRIMARY KEY CLUSTERED 
(
	[account_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
