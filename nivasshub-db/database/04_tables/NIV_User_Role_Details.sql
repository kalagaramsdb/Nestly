/****** Object:  Table [dbo].[NIV_User_Role_Details]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[NIV_User_Role_Details](
	[id] [bigint] IDENTITY(1,1) NOT NULL,
	[user_role_id] [bigint] NULL,
	[sub_role_id] [bigint] NULL,
	[category_id] [bigint] NULL,
	[assigned_on] [datetime] NULL,
	[updated_on] [datetime] NULL,
	[isactive] [varchar](20) NULL,
 CONSTRAINT [PK_NIV_User_Role_Details] PRIMARY KEY CLUSTERED 
(
	[id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
