/****** Object:  Table [dbo].[Niv_Intelligence_Ai_Model_Predictions]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Intelligence_Ai_Model_Predictions](
	[ai_model_prediction_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[model_name] [varchar](100) NULL,
	[entity_type] [varchar](50) NULL,
	[entity_id] [bigint] NULL,
	[prediction_value] [numeric](14, 4) NULL,
	[confidence_score] [numeric](5, 4) NULL,
	[predicted_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Intelligence_Ai_Model_Predictions] PRIMARY KEY CLUSTERED 
(
	[ai_model_prediction_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
