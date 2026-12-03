/****** Object:  Table [dbo].[Niv_Community_Amenities_Blackout_Dates]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Community_Amenities_Blackout_Dates](
	[blackout_date_id] [bigint] IDENTITY(1,1) NOT NULL,
	[amenity_id] [bigint] NOT NULL,
	[blackout_date] [datetime] NULL,
	[reason] [varchar](150) NULL,
 CONSTRAINT [PK_Niv_Community_Amenities_Blackout_Dates] PRIMARY KEY CLUSTERED 
(
	[blackout_date_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
