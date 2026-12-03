/****** Object:  Table [dbo].[Niv_Operations_Visitor_Parking_Logs]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Operations_Visitor_Parking_Logs](
	[parking_logs_id] [bigint] IDENTITY(1,1) NOT NULL,
	[parking_slot_id] [bigint] NOT NULL,
	[society_id] [bigint] NOT NULL,
	[visitor_entry_log_id] [bigint] NOT NULL,
	[vehicle_number] [varchar](20) NULL,
	[in_time] [datetime] NULL,
	[out_time] [datetime] NULL,
	[charges_applicable] [varchar](10) NULL,
	[amount] [numeric](18, 0) NULL,
	[status] [varchar](10) NULL,
 CONSTRAINT [PK_Niv_Operations_Visitor_Parking_Logs] PRIMARY KEY CLUSTERED 
(
	[parking_logs_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
