/****** Object:  Table [dbo].[NIV_FCM_Device_Tokens]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[NIV_FCM_Device_Tokens](
	[tokenid] [bigint] IDENTITY(1,1) NOT NULL,
	[userid] [bigint] NULL,
	[fcm_token] [varchar](900) NULL,
	[device_platform] [varchar](50) NULL,
	[dinfo] [varchar](500) NULL,
	[ipadd] [varchar](500) NULL,
	[isactive] [char](10) NULL,
	[created_on] [datetime] NULL,
	[updated_on] [datetime] NULL,
 CONSTRAINT [PK_NIV_FCM_Device_Tokens] PRIMARY KEY CLUSTERED 
(
	[tokenid] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY],
 CONSTRAINT [IX_NIV_FCM_Device_Tokens] UNIQUE NONCLUSTERED 
(
	[fcm_token] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
