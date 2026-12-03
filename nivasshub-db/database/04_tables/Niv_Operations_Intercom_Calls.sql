/****** Object:  Table [dbo].[Niv_Operations_Intercom_Calls]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Operations_Intercom_Calls](
	[intercom_calls_id] [bigint] NOT NULL,
	[gate_id] [bigint] NULL,
	[unit_id] [bigint] NULL,
	[initiated_by] [varchar](20) NULL,
	[call_status] [varchar](20) NULL,
	[duration_seconds] [int] NULL,
	[recording_url] [text] NULL,
	[called_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Operations_Intercom_Calls] PRIMARY KEY CLUSTERED 
(
	[intercom_calls_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
