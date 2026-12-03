/****** Object:  Table [dbo].[Niv_Finance_Maintenance_Charge_Heads]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Finance_Maintenance_Charge_Heads](
	[maintenance_charge_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[maintenance_charge_name] [varchar](30) NOT NULL,
	[calculation_type] [varchar](30) NULL,
	[gst_applicable] [varchar](20) NULL,
	[gst_percent] [numeric](5, 2) NULL,
 CONSTRAINT [PK_Niv_Finance_Maintenance_Charge_Heads] PRIMARY KEY CLUSTERED 
(
	[maintenance_charge_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
