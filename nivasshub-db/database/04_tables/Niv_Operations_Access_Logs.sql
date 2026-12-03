/****** Object:  Table [dbo].[Niv_Operations_Access_Logs]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Operations_Access_Logs](
	[access_logs_id] [bigint] IDENTITY(1,1) NOT NULL,
	[device_id] [bigint] NULL,
	[credential_id] [bigint] NULL,
	[visitor_entry_log_id] [bigint] NULL,
	[access_result] [varchar](20) NULL,
	[access_method] [varchar](20) NULL,
	[accessed_on] [datetime] NULL,
	[photo_url] [text] NULL,
 CONSTRAINT [PK_Niv_Operations_Access_Logs] PRIMARY KEY CLUSTERED 
(
	[access_logs_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
