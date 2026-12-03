/****** Object:  Table [dbo].[Niv_Feature_Flags]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Feature_Flags](
	[feature_flag_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[feature_key] [varchar](100) NOT NULL,
	[is_enabled] [varchar](20) NULL,
	[overridden_by] [bigint] NULL,
	[overridden_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Feature_Flags] PRIMARY KEY CLUSTERED 
(
	[feature_flag_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
