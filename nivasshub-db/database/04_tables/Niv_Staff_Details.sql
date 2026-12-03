/****** Object:  Table [dbo].[Niv_Staff_Details]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Staff_Details](
	[staff_id] [bigint] IDENTITY(1,1) NOT NULL,
	[soc_id] [bigint] NOT NULL,
	[staff_type] [varchar](30) NOT NULL,
	[employee_code] [varchar](30) NULL,
	[joining_date] [date] NULL,
	[exit_date] [datetime] NULL,
	[vendor_id] [bigint] NOT NULL,
	[status] [varchar](10) NULL,
 CONSTRAINT [PK_Niv_Staff_Details] PRIMARY KEY CLUSTERED 
(
	[staff_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
