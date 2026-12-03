/****** Object:  Table [dbo].[Niv_Finance_Gst_Filings]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Finance_Gst_Filings](
	[gst_filings_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[period_month] [int] NOT NULL,
	[period_year] [int] NOT NULL,
	[gstr_type] [varchar](20) NULL,
	[total_taxable_value] [numeric](14, 2) NULL,
	[total_gst_collected] [numeric](14, 2) NULL,
	[total_itc] [numeric](14, 2) NULL,
	[filed_date] [date] NULL,
	[filing_reference] [varchar](100) NULL,
	[status] [varchar](20) NULL,
 CONSTRAINT [PK_Niv_Finance_Gst_Filings] PRIMARY KEY CLUSTERED 
(
	[gst_filings_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
