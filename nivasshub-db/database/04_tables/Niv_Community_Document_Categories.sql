/****** Object:  Table [dbo].[Niv_Community_Document_Categories]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Community_Document_Categories](
	[document_categories_id] [bigint] IDENTITY(1,1) NOT NULL,
	[document_name] [varchar](200) NOT NULL,
	[document_file_path] [text] NULL,
	[status] [varchar](10) NULL,
 CONSTRAINT [PK_Niv_Community_Document_Categories] PRIMARY KEY CLUSTERED 
(
	[document_categories_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
