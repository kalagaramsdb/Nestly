/****** Object:  Table [dbo].[Niv_Intelligence_Report_Exports]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Intelligence_Report_Exports](
	[report_export_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[requested_by] [varchar](500) NULL,
	[report_type] [varchar](50) NULL,
	[filters_json] [nvarchar](max) NULL,
	[file_url] [text] NULL,
	[generated_at] [datetime] NULL,
	[expires_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Intelligence_Report_Exports] PRIMARY KEY CLUSTERED 
(
	[report_export_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
