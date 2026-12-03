/****** Object:  Table [dbo].[Niv_Floors]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Floors](
	[floor_id] [bigint] IDENTITY(1,1) NOT NULL,
	[tower_id] [bigint] NOT NULL,
	[floor_number] [int] NOT NULL,
	[floor_name] [varchar](50) NULL,
	[created_on] [datetime] NULL,
	[updated_on] [datetime] NULL,
	[isactive] [varchar](20) NULL,
	[soc_id] [bigint] NULL,
 CONSTRAINT [PK_Niv_Floors] PRIMARY KEY CLUSTERED 
(
	[floor_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
