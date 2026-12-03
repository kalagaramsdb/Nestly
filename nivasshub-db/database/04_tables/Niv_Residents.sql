/****** Object:  Table [dbo].[Niv_Residents]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Residents](
	[residents_id] [bigint] IDENTITY(1,1) NOT NULL,
	[user_id] [varchar](500) NOT NULL,
	[soc_id] [bigint] NOT NULL,
	[unit_id] [bigint] NOT NULL,
	[resident_type] [varchar](50) NOT NULL,
	[relationship] [varchar](75) NULL,
	[primary_contact_id] [bigint] NOT NULL,
	[move_in_date] [datetime] NULL,
	[move_out_date] [datetime] NULL,
	[is_active] [varchar](5) NULL,
	[mobile_number] [varbinary](500) NULL,
	[email] [varbinary](500) NULL,
	[floorid] [bigint] NULL,
	[towerid] [bigint] NULL,
 CONSTRAINT [PK_Niv_Residents] PRIMARY KEY CLUSTERED 
(
	[residents_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
