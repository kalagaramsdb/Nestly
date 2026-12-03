/****** Object:  Table [dbo].[Niv_Intillegence_Chatbot_Messages]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Intillegence_Chatbot_Messages](
	[chatbot_message_id] [bigint] IDENTITY(1,1) NOT NULL,
	[conversation_id] [bigint] NOT NULL,
	[sender] [varchar](10) NULL,
	[message_text] [text] NULL,
	[intent_detected] [varchar](100) NULL,
	[confidence_score] [numeric](5, 4) NULL,
	[sent_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Intillegence_Chatbot_Messages] PRIMARY KEY CLUSTERED 
(
	[chatbot_message_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
