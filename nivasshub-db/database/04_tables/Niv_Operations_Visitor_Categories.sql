/****** Object:  Table [dbo].[Niv_Operations_Visitor_Categories]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Operations_Visitor_Categories](
	[cat_id] [bigint] IDENTITY(1,1) NOT NULL,
	[cat_name] [varchar](150) NOT NULL,
	[status] [varchar](20) NOT NULL,
	[description] [varchar](200) NULL,
 CONSTRAINT [PK_Niv_Operations_Visitor_Categories] PRIMARY KEY CLUSTERED 
(
	[cat_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
