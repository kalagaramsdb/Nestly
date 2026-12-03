/****** Object:  Table [dbo].[Niv_Webhook_Endpoints]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Webhook_Endpoints](
	[webhook_endpoint_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NULL,
	[name] [varchar](100) NOT NULL,
	[url] [text] NOT NULL,
	[event_types] [nvarchar](max) NULL,
	[secret_token] [varchar](100) NULL,
	[is_active] [varchar](20) NULL,
	[last_triggered_at] [datetime] NULL,
	[created_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Webhook_Endpoints] PRIMARY KEY CLUSTERED 
(
	[webhook_endpoint_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
