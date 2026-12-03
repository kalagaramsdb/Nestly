/****** Object:  Table [dbo].[Niv_Operations_Access_Devices]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Operations_Access_Devices](
	[access_devices_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[gate_id] [bigint] NOT NULL,
	[device_type] [varchar](30) NULL,
	[device_serial] [varchar](100) NULL,
	[ip_address] [varchar](50) NULL,
	[vendor_name] [varchar](100) NULL,
	[installed_on] [datetime] NULL,
	[status] [varchar](10) NULL,
 CONSTRAINT [PK_Niv_Operations_Access_Devices] PRIMARY KEY CLUSTERED 
(
	[access_devices_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
