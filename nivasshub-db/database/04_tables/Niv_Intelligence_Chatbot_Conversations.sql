/****** Object:  Table [dbo].[Niv_Intelligence_Chatbot_Conversations]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Intelligence_Chatbot_Conversations](
	[chatbot_conversation_id] [bigint] IDENTITY(1,1) NOT NULL,
	[user_id] [varchar](500) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[started_at] [datetime] NULL,
	[ended_at] [datetime] NULL,
	[channel] [varchar](20) NULL,
	[status] [varchar](20) NULL,
 CONSTRAINT [PK_Niv_Intelligence_Chatbot_Conversations] PRIMARY KEY CLUSTERED 
(
	[chatbot_conversation_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
