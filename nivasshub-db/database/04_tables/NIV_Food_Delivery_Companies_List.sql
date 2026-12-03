/****** Object:  Table [dbo].[NIV_Food_Delivery_Companies_List]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[NIV_Food_Delivery_Companies_List](
	[food_delivery_company_id] [bigint] IDENTITY(1,1) NOT NULL,
	[delivry_company_name] [varchar](300) NULL,
	[icon_image] [varchar](max) NULL,
	[status] [char](5) NULL,
	[updated_by] [bigint] NULL,
	[updated_on] [datetime] NULL,
 CONSTRAINT [PK_NIV_Food_Delivery_Companies_List] PRIMARY KEY CLUSTERED 
(
	[food_delivery_company_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
