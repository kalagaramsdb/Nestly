/****** Object:  Table [dbo].[Niv_Society_Settings]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Society_Settings](
	[setting_id] [bigint] NOT NULL,
	[soc_id] [bigint] NOT NULL,
	[settings_key] [varchar](150) NOT NULL,
	[value] [text] NULL,
 CONSTRAINT [PK_Niv_Society_Settings] PRIMARY KEY CLUSTERED 
(
	[setting_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
