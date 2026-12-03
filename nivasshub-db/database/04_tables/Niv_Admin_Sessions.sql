/****** Object:  Table [dbo].[Niv_Admin_Sessions]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Admin_Sessions](
	[admin_session_id] [bigint] IDENTITY(1,1) NOT NULL,
	[admin_user_id] [bigint] NOT NULL,
	[device_info] [varchar](200) NULL,
	[ip_address] [varchar](45) NULL,
	[started_at] [datetime] NULL,
	[expires_at] [datetime] NOT NULL,
	[revoked_at] [datetime] NULL,
	[session_token] [varbinary](max) NOT NULL,
	[soc_id] [bigint] NULL,
 CONSTRAINT [PK_Niv_Admin_Sessions] PRIMARY KEY CLUSTERED 
(
	[admin_session_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
