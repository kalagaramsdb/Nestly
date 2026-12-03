/****** Object:  Table [dbo].[Niv_Admin_Audit_Logs]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Admin_Audit_Logs](
	[admin_audit_log_id] [bigint] IDENTITY(1,1) NOT NULL,
	[admin_user_id] [bigint] NOT NULL,
	[society_id] [bigint] NULL,
	[action] [varchar](50) NOT NULL,
	[module_name] [varchar](100) NOT NULL,
	[entity_type] [varchar](50) NULL,
	[entity_id] [bigint] NULL,
	[old_value_json] [nvarchar](max) NULL,
	[new_value_json] [nvarchar](max) NULL,
	[ip_address] [varchar](45) NULL,
	[user_agent] [text] NULL,
	[created_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Admin_Audit_Logs] PRIMARY KEY CLUSTERED 
(
	[admin_audit_log_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
