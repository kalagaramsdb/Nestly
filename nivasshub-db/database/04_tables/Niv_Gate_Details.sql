/****** Object:  Table [dbo].[Niv_Gate_Details]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Gate_Details](
	[gate_id] [bigint] IDENTITY(1,1) NOT NULL,
	[soc_id] [bigint] NOT NULL,
	[gate_name] [varchar](500) NOT NULL,
	[gate_type] [varchar](20) NULL,
	[location] [nvarchar](max) NULL,
	[status] [varchar](20) NULL,
 CONSTRAINT [PK_Niv_Gate_Details] PRIMARY KEY CLUSTERED 
(
	[gate_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
