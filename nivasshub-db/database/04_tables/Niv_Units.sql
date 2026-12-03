/****** Object:  Table [dbo].[Niv_Units]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Units](
	[units_id] [bigint] IDENTITY(1,1) NOT NULL,
	[tower_id] [bigint] NOT NULL,
	[floor_id] [bigint] NOT NULL,
	[unit_number] [varchar](20) NOT NULL,
	[unit_type_bhk] [varchar](20) NULL,
	[carpet_area] [numeric](18, 0) NULL,
	[super_area] [numeric](18, 0) NULL,
	[status] [varchar](20) NULL,
	[created_on] [datetime] NULL,
	[updated_on] [datetime] NULL,
	[soc_id] [bigint] NULL,
 CONSTRAINT [PK_Niv_Units] PRIMARY KEY CLUSTERED 
(
	[units_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
