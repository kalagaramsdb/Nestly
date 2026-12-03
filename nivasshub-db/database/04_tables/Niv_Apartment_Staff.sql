/****** Object:  Table [dbo].[Niv_Apartment_Staff]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Apartment_Staff](
	[apartment_staff_id] [bigint] IDENTITY(1,1) NOT NULL,
	[apartment_id] [bigint] NULL,
	[staff_id] [bigint] NULL,
	[assocoation_type] [varchar](30) NULL,
	[status] [varchar](10) NULL,
	[created_on] [datetime] NULL,
	[updated_on] [datetime] NULL,
 CONSTRAINT [PK_Niv_Apartment_Staff] PRIMARY KEY CLUSTERED 
(
	[apartment_staff_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
