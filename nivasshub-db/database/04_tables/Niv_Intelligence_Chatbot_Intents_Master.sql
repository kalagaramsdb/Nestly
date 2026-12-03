/****** Object:  Table [dbo].[Niv_Intelligence_Chatbot_Intents_Master]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Intelligence_Chatbot_Intents_Master](
	[chatbot_intents_master_id] [bigint] IDENTITY(1,1) NOT NULL,
	[intent_name] [varchar](100) NOT NULL,
	[module_mapping] [varchar](100) NULL,
	[sample_utterances] [nvarchar](max) NULL,
	[response_template] [text] NULL,
 CONSTRAINT [PK_Niv_Intelligence_Chatbot_Intents_Master] PRIMARY KEY CLUSTERED 
(
	[chatbot_intents_master_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
