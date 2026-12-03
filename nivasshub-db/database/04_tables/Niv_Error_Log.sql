/****** Object:  Table [dbo].[Niv_Error_Log]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Error_Log](
	[error_log_id] [bigint] IDENTITY(1,1) NOT NULL,
	[trace_id] [uniqueidentifier] NOT NULL,
	[procedure_name] [nvarchar](200) NULL,
	[error_number] [int] NULL,
	[error_message] [nvarchar](4000) NULL,
	[error_line] [int] NULL,
	[created_on] [datetime] NOT NULL,
PRIMARY KEY CLUSTERED 
(
	[error_log_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
