/****** Object:  Table [dbo].[Niv_Operations_Package_Logs]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Operations_Package_Logs](
	[package_logs_id] [bigint] IDENTITY(1,1) NOT NULL,
	[soc_id] [bigint] NULL,
	[unit_id] [bigint] NULL,
	[resident_id] [bigint] NULL,
	[courier_companu_id] [bigint] NULL,
	[tracking_number] [varchar](100) NULL,
	[received_by_staff_id] [bigint] NULL,
	[gate_id] [bigint] NULL,
	[received_on] [datetime] NULL,
	[locker_id] [bigint] NULL,
	[photo_url] [text] NULL,
	[storage_location] [varchar](20) NULL,
	[otp_for_pickup] [varchar](10) NULL,
	[status] [varchar](20) NULL,
	[collected_by] [varchar](100) NULL,
	[collected_on] [datetime] NULL,
	[collected_by_type] [varchar](20) NULL,
	[proxy_name] [varchar](100) NULL,
 CONSTRAINT [PK_Niv_Operations_Package_Logs] PRIMARY KEY CLUSTERED 
(
	[package_logs_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
