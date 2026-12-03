/****** Object:  Table [dbo].[Niv_Operations_Frequest_Visitors]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Operations_Frequest_Visitors](
	[id] [bigint] NOT NULL,
	[resident_id] [bigint] NOT NULL,
	[visitor_id] [bigint] NOT NULL,
	[label] [varchar](50) NULL,
	[access_valid_from] [datetime] NULL,
	[access_valid_to] [datetime] NULL,
	[days_allowed] [varchar](max) NULL,
	[status] [varchar](10) NULL,
 CONSTRAINT [PK_Niv_Operations_Frequest_Visitors] PRIMARY KEY CLUSTERED 
(
	[id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
