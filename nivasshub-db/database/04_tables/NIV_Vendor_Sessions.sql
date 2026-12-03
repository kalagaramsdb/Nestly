/****** Object:  Table [dbo].[NIV_Vendor_Sessions]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[NIV_Vendor_Sessions](
	[sessionId] [bigint] IDENTITY(1,1) NOT NULL,
	[Vendorid] [bigint] NULL,
	[soc_id] [bigint] NULL,
	[session_token] [varbinary](max) NULL,
	[refresh_token] [varbinary](max) NULL,
	[device_info] [varchar](500) NULL,
	[ipaddress] [varchar](100) NULL,
	[country_code] [varchar](20) NULL,
	[login_method] [varchar](10) NULL,
	[created_on] [datetime] NULL,
	[lastactivity_On] [datetime] NULL,
	[expires_on] [datetime] NULL,
	[isactive] [varchar](10) NULL,
	[revoked_on] [datetime] NULL,
 CONSTRAINT [PK_NIV_Vendor_Sessions] PRIMARY KEY CLUSTERED 
(
	[sessionId] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
