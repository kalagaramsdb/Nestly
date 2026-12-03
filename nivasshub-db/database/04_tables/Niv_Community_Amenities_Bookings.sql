/****** Object:  Table [dbo].[Niv_Community_Amenities_Bookings]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Community_Amenities_Bookings](
	[booking_id] [bigint] IDENTITY(1,1) NOT NULL,
	[amenity_id] [bigint] NOT NULL,
	[slot_id] [bigint] NOT NULL,
	[resident_id] [bigint] NOT NULL,
	[unit_id] [bigint] NOT NULL,
	[booking_date] [datetime] NULL,
	[start_time] [datetime] NULL,
	[end_time] [datetime] NULL,
	[guests_count] [int] NULL,
	[amount_paid] [numeric](10, 2) NULL,
	[payment_id] [bigint] NULL,
	[status] [varchar](20) NULL,
	[cancellation_reason] [text] NULL,
	[created_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Community_Amenities_Bookings] PRIMARY KEY CLUSTERED 
(
	[booking_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
