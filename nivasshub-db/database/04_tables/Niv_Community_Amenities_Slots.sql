/****** Object:  Table [dbo].[Niv_Community_Amenities_Slots]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Community_Amenities_Slots](
	[slot_id] [bigint] IDENTITY(1,1) NOT NULL,
	[amenity_id] [bigint] NOT NULL,
	[day_of_week] [smallint] NULL,
	[start_time] [datetime] NULL,
	[end_time] [datetime] NULL,
	[max_concurrent_bookings] [int] NULL,
 CONSTRAINT [PK_Niv_Community_Amenities_Slots] PRIMARY KEY CLUSTERED 
(
	[slot_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
