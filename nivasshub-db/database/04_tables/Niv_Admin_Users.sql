/****** Object:  Table [dbo].[Niv_Admin_Users]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Admin_Users](
	[admin_user_id] [bigint] IDENTITY(1,1) NOT NULL,
	[user_id] [bigint] NOT NULL,
	[society_id] [bigint] NULL,
	[role_id] [bigint] NOT NULL,
	[is_active] [varchar](20) NULL,
	[mfa_enabled] [varchar](20) NULL,
	[last_login_at] [datetime] NULL,
	[ip_allowlist] [varchar](max) NULL,
	[session_timeout_mins] [int] NULL,
	[created_at] [datetime] NULL,
	[password_hash] [varbinary](max) NULL,
 CONSTRAINT [PK_Niv_Admin_Users] PRIMARY KEY CLUSTERED 
(
	[admin_user_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
