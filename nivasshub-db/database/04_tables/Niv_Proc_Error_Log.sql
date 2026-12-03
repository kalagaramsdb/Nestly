/****** Object:  Table [dbo].[Niv_Proc_Error_Log]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Proc_Error_Log](
	[error_log_id] [bigint] IDENTITY(1,1) NOT NULL,
	[request_id] [uniqueidentifier] NOT NULL,
	[procedure_name] [varchar](128) NOT NULL,
	[error_number] [int] NULL,
	[error_message] [nvarchar](4000) NULL,
	[error_line] [int] NULL,
	[user_id] [bigint] NULL,
	[ip_address] [varchar](45) NULL,
	[device_info] [varchar](250) NULL,
	[logged_on] [datetime2](3) NOT NULL,
 CONSTRAINT [PK_Niv_Proc_Error_Log] PRIMARY KEY CLUSTERED 
(
	[error_log_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
