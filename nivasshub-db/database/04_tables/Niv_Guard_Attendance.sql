/****** Object:  Table [dbo].[Niv_Guard_Attendance]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Guard_Attendance](
	[staff_attendance_id] [bigint] IDENTITY(1,1) NOT NULL,
	[staff_id] [bigint] NOT NULL,
	[roaster_id] [bigint] NOT NULL,
	[check_int_time] [datetime] NULL,
	[check_out_time] [datetime] NULL,
	[check_in_method] [varchar](20) NULL,
	[check_in_location] [nvarchar](max) NULL,
	[status] [varchar](20) NULL,
	[check_in_date] [date] NULL,
	[check_out_location] [nvarchar](max) NULL,
 CONSTRAINT [PK_Niv_Guard_Attendance] PRIMARY KEY CLUSTERED 
(
	[staff_attendance_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
