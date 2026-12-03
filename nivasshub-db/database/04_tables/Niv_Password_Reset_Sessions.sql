/****** Object:  Table [dbo].[Niv_Password_Reset_Sessions]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Password_Reset_Sessions](
	[reset_id] [bigint] IDENTITY(1,1) NOT NULL,
	[reset_token] [uniqueidentifier] NOT NULL,
	[user_id] [bigint] NOT NULL,
	[is_used] [bit] NOT NULL,
	[expires_at] [datetime] NOT NULL,
	[created_on] [datetime] NOT NULL,
 CONSTRAINT [PK_Niv_Password_Reset_Sessions] PRIMARY KEY CLUSTERED 
(
	[reset_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
