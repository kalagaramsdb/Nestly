/****** Object:  Table [dbo].[Niv_Aminities_List]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Aminities_List](
	[amenities_id] [bigint] NOT NULL,
	[soc_id] [bigint] NOT NULL,
	[name] [varchar](500) NOT NULL,
	[category] [varchar](100) NULL,
	[amenity_desc] [text] NULL,
	[aminity_location] [varchar](200) NULL,
	[created_on] [datetime] NULL,
	[updated_on] [datetime] NULL,
	[isactive] [varchar](10) NULL,
 CONSTRAINT [PK_Niv_Aminities_List] PRIMARY KEY CLUSTERED 
(
	[amenities_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
