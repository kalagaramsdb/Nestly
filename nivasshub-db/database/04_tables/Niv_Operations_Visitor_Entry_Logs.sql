/****** Object:  Table [dbo].[Niv_Operations_Visitor_Entry_Logs]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Operations_Visitor_Entry_Logs](
	[visitor_entry_logs_id] [bigint] IDENTITY(1,1) NOT NULL,
	[soc_id] [bigint] NOT NULL,
	[visitor_id] [bigint] NOT NULL,
	[pre_approval_id] [bigint] NOT NULL,
	[unit_id] [bigint] NOT NULL,
	[host_resident_id] [bigint] NOT NULL,
	[gate_id] [bigint] NOT NULL,
	[entry_guard_id] [bigint] NULL,
	[exit_guard_id] [bigint] NULL,
	[entry_time] [datetime] NULL,
	[exit_time] [datetime] NULL,
	[purpose] [varchar](200) NULL,
	[vehicle_number] [varchar](200) NULL,
	[status] [varchar](20) NULL,
	[denial_reason] [text] NULL,
	[entry_photo_url] [varbinary](max) NULL,
 CONSTRAINT [PK_Niv_Operations_Visitor_Entry_Logs] PRIMARY KEY CLUSTERED 
(
	[visitor_entry_logs_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
