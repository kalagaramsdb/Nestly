/****** Object:  Table [dbo].[Niv_Community_Poll_Result_Summary]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Community_Poll_Result_Summary](
	[poll_results_summary_id] [bigint] IDENTITY(1,1) NOT NULL,
	[poll_id] [bigint] NULL,
	[option_id] [bigint] NULL,
	[total_votes] [int] NULL,
	[total_weight] [numeric](10, 2) NULL,
	[computed_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Community_Poll_Result_Summary] PRIMARY KEY CLUSTERED 
(
	[poll_results_summary_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
