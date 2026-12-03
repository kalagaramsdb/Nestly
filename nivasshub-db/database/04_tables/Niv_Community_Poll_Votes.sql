/****** Object:  Table [dbo].[Niv_Community_Poll_Votes]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Community_Poll_Votes](
	[poll_vote_id] [bigint] IDENTITY(1,1) NOT NULL,
	[poll_id] [bigint] NOT NULL,
	[option_id] [bigint] NOT NULL,
	[resident_id] [bigint] NOT NULL,
	[unit_id] [bigint] NOT NULL,
	[voted_at] [datetime] NULL,
	[vote_weight] [numeric](5, 2) NULL,
 CONSTRAINT [PK_Niv_Community_Poll_Votes] PRIMARY KEY CLUSTERED 
(
	[poll_vote_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
