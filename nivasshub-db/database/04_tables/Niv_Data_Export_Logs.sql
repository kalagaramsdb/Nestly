/****** Object:  Table [dbo].[Niv_Data_Export_Logs]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Data_Export_Logs](
	[data_export_log_id] [bigint] IDENTITY(1,1) NOT NULL,
	[admin_user_id] [bigint] NOT NULL,
	[society_id] [bigint] NULL,
	[export_type] [varchar](50) NULL,
	[filters_json] [nvarchar](max) NULL,
	[row_count] [int] NULL,
	[file_url] [text] NULL,
	[exported_at] [datetime] NULL,
	[expires_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Data_Export_Logs] PRIMARY KEY CLUSTERED 
(
	[data_export_log_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
