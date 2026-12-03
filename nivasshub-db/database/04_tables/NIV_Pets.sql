/****** Object:  Table [dbo].[NIV_Pets]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[NIV_Pets](
	[pet_id] [bigint] IDENTITY(1,1) NOT NULL,
	[owner_id] [bigint] NOT NULL,
	[pet_type_id] [bigint] NOT NULL,
	[breed_id] [bigint] NULL,
	[pet_name] [varchar](100) NOT NULL,
	[date_of_birth] [date] NULL,
	[color] [varchar](50) NULL,
	[microchip_no] [varchar](30) NULL,
	[notes] [varchar](max) NULL,
	[vaccination_status] [char](1) NOT NULL,
	[vaccination_date] [datetime] NULL,
	[is_active] [char](1) NOT NULL,
	[created_on] [datetime] NOT NULL,
	[updated_on] [datetime] NULL,
	[photo_url] [varbinary](max) NULL,
	[colour] [varchar](200) NULL,
 CONSTRAINT [PK_NIV_Pets] PRIMARY KEY CLUSTERED 
(
	[pet_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
