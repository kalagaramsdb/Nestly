/****** Object:  Table [dbo].[Niv_Operations_Visitors]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Operations_Visitors](
	[visitor_id] [bigint] IDENTITY(1,1) NOT NULL,
	[soc_id] [bigint] NOT NULL,
	[visitor_name] [varchar](500) NULL,
	[visitor_mobile_cont_code] [varchar](20) NULL,
	[visitor_mobile] [varchar](20) NULL,
	[arrived_at_gate] [bigint] NULL,
	[vehicle_number] [varchar](50) NULL,
	[cat_id] [bigint] NULL,
	[company_name] [varchar](100) NULL,
	[status] [varchar](20) NULL,
	[photo_url] [varbinary](max) NULL,
	[id_proof_url] [varbinary](max) NULL,
 CONSTRAINT [PK_Niv_Operations_Visitors] PRIMARY KEY CLUSTERED 
(
	[visitor_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
