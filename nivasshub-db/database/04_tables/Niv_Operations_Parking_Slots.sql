/****** Object:  Table [dbo].[Niv_Operations_Parking_Slots]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Operations_Parking_Slots](
	[parking_slot_id] [bigint] IDENTITY(1,1) NOT NULL,
	[zone_id] [bigint] NOT NULL,
	[slot_number] [varchar](20) NOT NULL,
	[slot_type] [varchar](20) NULL,
	[status] [varchar](20) NULL,
 CONSTRAINT [PK_Niv_Operations_Parking_Slots] PRIMARY KEY CLUSTERED 
(
	[parking_slot_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
