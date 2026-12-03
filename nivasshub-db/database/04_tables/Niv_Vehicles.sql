/****** Object:  Table [dbo].[Niv_Vehicles]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Vehicles](
	[vehicle_id] [bigint] IDENTITY(1,1) NOT NULL,
	[resident_id] [bigint] NOT NULL,
	[vehicle_type] [varchar](20) NULL,
	[vehicle_registration_number] [varchar](30) NOT NULL,
	[vehicle_brand] [varchar](50) NULL,
	[vehicle_model] [varchar](500) NULL,
	[vehicle_colour] [varchar](70) NULL,
	[rfid_tag_number] [varchar](500) NULL,
	[parking_floor] [varchar](30) NULL,
	[parking_zone_id] [varchar](20) NULL,
	[created_on] [datetime] NULL,
	[updated_on] [datetime] NULL,
	[isactive] [varchar](20) NULL,
 CONSTRAINT [PK_Niv_Vehicles] PRIMARY KEY CLUSTERED 
(
	[vehicle_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
