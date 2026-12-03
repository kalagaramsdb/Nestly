/****** Object:  Table [dbo].[Niv_Vendor]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Vendor](
	[vendor_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[name] [varchar](150) NULL,
	[contact_person] [varchar](100) NULL,
	[service_type] [varchar](50) NULL,
	[contract_start] [date] NULL,
	[contract_end] [date] NULL,
	[contract_status] [varchar](10) NULL,
	[phone] [varbinary](max) NULL,
	[cont_code] [varchar](20) NULL,
 CONSTRAINT [PK_Niv_Vendor] PRIMARY KEY CLUSTERED 
(
	[vendor_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
