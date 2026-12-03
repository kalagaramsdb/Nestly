/****** Object:  Table [dbo].[Niv_Units_Ownership]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Units_Ownership](
	[unit_ownership_id] [bigint] IDENTITY(1,1) NOT NULL,
	[unit_id] [bigint] NOT NULL,
	[resident_id] [bigint] NOT NULL,
	[start_date] [datetime] NULL,
	[end_date] [datetime] NULL,
	[is_primary] [varchar](5) NULL,
 CONSTRAINT [PK_Niv_Units_Ownership] PRIMARY KEY CLUSTERED 
(
	[unit_ownership_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
