/****** Object:  Table [dbo].[NIV_Staff_Registration_Token]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[NIV_Staff_Registration_Token](
	[session_ID] [bigint] IDENTITY(1,1) NOT NULL,
	[vid] [bigint] NULL,
	[session_token] [varbinary](max) NULL,
	[is_registration_completed] [varchar](10) NULL,
	[ip_address] [varchar](max) NULL,
	[user_agent] [varchar](max) NULL,
	[current_step] [varchar](20) NULL,
	[created_on] [datetime] NULL,
	[updated_on] [datetime] NULL,
	[expires_at] [datetime] NULL,
	[isactive] [varchar](10) NULL,
 CONSTRAINT [PK_NIV_Staff_Registration_Token] PRIMARY KEY CLUSTERED 
(
	[session_ID] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
