/****** Object:  Table [dbo].[Niv_ZipCode_Pattern]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_ZipCode_Pattern](
	[id] [int] IDENTITY(1,1) NOT NULL,
	[country_short_code] [varchar](5) NOT NULL,
	[zip_pattern] [varchar](50) NOT NULL,
	[sample_format] [varchar](50) NULL,
	[description] [varchar](100) NULL,
PRIMARY KEY CLUSTERED 
(
	[id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
