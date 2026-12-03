/****** Object:  Table [dbo].[Niv_Apartment_Staff_Access_Logs]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Apartment_Staff_Access_Logs](
	[staff_access_logs_id] [bigint] IDENTITY(1,1) NOT NULL,
	[apartment_staff_id] [bigint] NULL,
	[gate_id] [bigint] NULL,
	[checkin_time] [datetime] NULL,
	[checkout_time] [datetime] NULL,
	[entry_approved_by] [varchar](500) NULL,
	[remarks] [varchar](250) NULL,
 CONSTRAINT [PK_Niv_Apartment_Staff_Access_Logs] PRIMARY KEY CLUSTERED 
(
	[staff_access_logs_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
