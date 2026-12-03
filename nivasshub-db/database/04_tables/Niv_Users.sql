/****** Object:  Table [dbo].[Niv_Users]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Users](
	[id] [bigint] IDENTITY(1,1) NOT NULL,
	[user_id] [varchar](500) NOT NULL,
	[name] [varchar](500) NOT NULL,
	[profile_pic_url] [text] NULL,
	[user_type] [varchar](30) NOT NULL,
	[isactive] [varchar](20) NULL,
	[email_verified] [varchar](10) NULL,
	[mobile_verified] [varchar](10) NULL,
	[created_on] [datetime] NULL,
	[updated_on] [datetime] NULL,
	[last_login_at] [datetime] NULL,
	[email] [varbinary](max) NULL,
	[mobile_number] [varbinary](max) NULL,
	[Password_hash] [varbinary](max) NULL,
	[soc_id] [bigint] NOT NULL,
	[mobile_Country_Code] [varchar](10) NULL,
	[login_Access] [char](2) NULL,
 CONSTRAINT [PK_Niv_Users] PRIMARY KEY CLUSTERED 
(
	[id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
