/****** Object:  Table [dbo].[Niv_Community_Notices]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Community_Notices](
	[notice_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[category_id] [bigint] NULL,
	[title] [varchar](200) NOT NULL,
	[description] [text] NULL,
	[attachment_urls] [varchar](1000) NULL,
	[target_audience] [varchar](30) NULL,
	[target_ids] [varchar](max) NULL,
	[posted_by] [varchar](500) NULL,
	[valid_from] [datetime] NULL,
	[valid_to] [datetime] NULL,
	[is_pinned] [varchar](10) NULL,
	[created_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Community_Notices] PRIMARY KEY CLUSTERED 
(
	[notice_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
