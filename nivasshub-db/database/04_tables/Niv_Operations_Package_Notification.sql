/****** Object:  Table [dbo].[Niv_Operations_Package_Notification]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Operations_Package_Notification](
	[id] [bigint] NOT NULL,
	[package_notify_id] [bigint] NOT NULL,
	[resident_id] [bigint] NOT NULL,
	[channel] [varchar](20) NULL,
	[sent_at] [datetime] NULL,
	[read_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Operations_Package_Notification] PRIMARY KEY CLUSTERED 
(
	[id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
