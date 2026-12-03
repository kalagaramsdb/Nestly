/****** Object:  Table [dbo].[Niv_Community_Notice_Acknowledgements]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Community_Notice_Acknowledgements](
	[acknowledgement_id] [bigint] IDENTITY(1,1) NOT NULL,
	[notice_id] [bigint] NOT NULL,
	[resident_id] [bigint] NOT NULL,
	[viewed_at] [datetime] NULL,
	[acknowledged_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Community_Notice_Acknowledgements] PRIMARY KEY CLUSTERED 
(
	[acknowledgement_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
