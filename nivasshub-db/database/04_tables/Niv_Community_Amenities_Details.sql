/****** Object:  Table [dbo].[Niv_Community_Amenities_Details]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Community_Amenities_Details](
	[aminities_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[name] [varchar](200) NOT NULL,
	[category] [varchar](50) NULL,
	[description] [text] NULL,
	[capacity] [numeric](18, 0) NULL,
	[image_units] [text] NULL,
	[booking_type] [nchar](10) NULL,
	[advance_booking_days] [numeric](18, 0) NULL,
	[cancellation_policy] [text] NULL,
	[requires_approvals] [varchar](10) NULL,
	[status] [varchar](10) NULL,
 CONSTRAINT [PK_Niv_Community_Amenities_Details] PRIMARY KEY CLUSTERED 
(
	[aminities_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
