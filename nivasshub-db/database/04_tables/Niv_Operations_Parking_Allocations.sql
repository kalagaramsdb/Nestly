/****** Object:  Table [dbo].[Niv_Operations_Parking_Allocations]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Operations_Parking_Allocations](
	[parking_allocation_id] [bigint] IDENTITY(1,1) NOT NULL,
	[slot_id] [bigint] NOT NULL,
	[society_id] [bigint] NOT NULL,
	[unit_id] [bigint] NOT NULL,
	[resident_id] [bigint] NOT NULL,
	[vehicle_id] [bigint] NULL,
	[allocation_type] [varchar](20) NULL,
	[start_date] [datetime] NULL,
	[end_date] [datetime] NULL,
	[monthly_fee] [numeric](18, 0) NULL,
	[status] [varchar](20) NULL,
 CONSTRAINT [PK_Niv_Operations_Parking_Allocations] PRIMARY KEY CLUSTERED 
(
	[parking_allocation_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
