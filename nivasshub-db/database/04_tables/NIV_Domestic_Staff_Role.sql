/****** Object:  Table [dbo].[NIV_Domestic_Staff_Role]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[NIV_Domestic_Staff_Role](
	[staff_role_id] [bigint] IDENTITY(1,1) NOT NULL,
	[role_code] [varchar](30) NOT NULL,
	[role_name] [nvarchar](100) NOT NULL,
	[category] [varchar](30) NOT NULL,
	[description] [nvarchar](300) NULL,
	[display_order] [int] NOT NULL,
	[is_active] [char](1) NOT NULL,
	[created_at] [datetime] NOT NULL,
	[updated_on] [datetime] NOT NULL,
	[created_by] [bigint] NULL,
PRIMARY KEY CLUSTERED 
(
	[staff_role_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY],
UNIQUE NONCLUSTERED 
(
	[role_code] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
