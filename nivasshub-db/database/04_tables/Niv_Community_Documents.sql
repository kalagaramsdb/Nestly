/****** Object:  Table [dbo].[Niv_Community_Documents]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Community_Documents](
	[document_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[category_id] [bigint] NULL,
	[title] [varchar](200) NOT NULL,
	[description] [text] NULL,
	[file_url] [text] NOT NULL,
	[file_type] [varchar](20) NULL,
	[file_size] [bigint] NULL,
	[visibility] [varchar](20) NULL,
	[uploaded_by] [varchar](500) NULL,
	[version] [int] NULL,
	[uploaded_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Community_Documents] PRIMARY KEY CLUSTERED 
(
	[document_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
