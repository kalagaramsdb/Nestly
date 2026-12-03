/****** Object:  Table [dbo].[NIV_Relation_Categories]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[NIV_Relation_Categories](
	[category_id] [int] IDENTITY(1,1) NOT NULL,
	[category_code] [varchar](20) NOT NULL,
	[category_name] [varchar](50) NOT NULL,
	[sort_order] [smallint] NOT NULL,
	[is_active] [varchar](5) NOT NULL,
PRIMARY KEY CLUSTERED 
(
	[category_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
