/****** Object:  Table [dbo].[Niv_Duty_Roaster_Guard]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Duty_Roaster_Guard](
	[id] [bigint] IDENTITY(1,1) NOT NULL,
	[soc_id] [bigint] NOT NULL,
	[staff_id] [bigint] NOT NULL,
	[shift_id] [bigint] NOT NULL,
	[gate_id] [bigint] NOT NULL,
	[duty_date] [datetime] NOT NULL,
	[status] [varchar](20) NOT NULL,
	[assigned_zone] [varchar](100) NULL,
 CONSTRAINT [PK_Niv_Duty_Roaster_Guard] PRIMARY KEY CLUSTERED 
(
	[id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
