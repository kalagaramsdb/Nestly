/****** Object:  Table [dbo].[Niv_Towers]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Towers](
	[tower_id] [bigint] IDENTITY(1,1) NOT NULL,
	[soc_id] [bigint] NOT NULL,
	[tower_name] [varchar](50) NOT NULL,
	[tower_code] [varchar](20) NULL,
	[total_floors] [int] NULL,
	[total_units] [int] NULL,
	[created_on] [datetime] NULL,
	[updated_on] [datetime] NULL,
	[isactive] [varchar](20) NULL,
 CONSTRAINT [PK_Niv_Towers] PRIMARY KEY CLUSTERED 
(
	[tower_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
