/****** Object:  Table [dbo].[Niv_Permissions]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Permissions](
	[permission_id] [bigint] IDENTITY(1,1) NOT NULL,
	[module_name] [varchar](100) NOT NULL,
	[action] [varchar](20) NOT NULL,
	[module_group] [varchar](50) NOT NULL,
 CONSTRAINT [PK_Niv_Permissions] PRIMARY KEY CLUSTERED 
(
	[permission_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
