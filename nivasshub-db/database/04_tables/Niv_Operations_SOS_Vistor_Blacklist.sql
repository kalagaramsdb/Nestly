/****** Object:  Table [dbo].[Niv_Operations_SOS_Vistor_Blacklist]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Operations_SOS_Vistor_Blacklist](
	[id] [bigint] NOT NULL,
	[society_id] [bigint] NOT NULL,
	[name] [varchar](100) NULL,
	[phone] [varchar](20) NULL,
	[id_proof_url] [text] NULL,
	[reason] [text] NULL,
	[added_by] [varchar](500) NULL,
 CONSTRAINT [PK_Niv_Operations_SOS_Vistor_Blacklist] PRIMARY KEY CLUSTERED 
(
	[id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
