/****** Object:  Table [dbo].[Niv_Community_Polls]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Community_Polls](
	[poll_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[title] [varchar](200) NOT NULL,
	[description] [text] NULL,
	[poll_type] [varchar](20) NULL,
	[created_by] [varchar](500) NULL,
	[start_date] [datetime] NULL,
	[end_date] [datetime] NULL,
	[is_anonymous] [varchar](20) NULL,
	[eligible_voters] [varchar](20) NULL,
	[status] [varchar](20) NULL,
 CONSTRAINT [PK_Niv_Community_Polls] PRIMARY KEY CLUSTERED 
(
	[poll_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
