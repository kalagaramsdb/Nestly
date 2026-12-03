/****** Object:  Table [dbo].[Niv_KYC_Document_Master]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_KYC_Document_Master](
	[document_name_id] [bigint] IDENTITY(1,1) NOT NULL,
	[document_name] [varchar](100) NOT NULL,
	[document_code] [varchar](50) NOT NULL,
	[description] [text] NOT NULL,
	[is_mandatory] [varchar](10) NOT NULL,
	[is_active] [varchar](10) NOT NULL,
	[created_on] [datetime] NOT NULL,
	[updated_on] [datetime] NOT NULL,
	[updated_by] [bigint] NOT NULL,
	[user_type] [varchar](100) NULL,
	[kyc_for] [varchar](20) NULL,
	[country_code] [varchar](10) NULL,
 CONSTRAINT [PK_Niv_KYC_Document_Master] PRIMARY KEY CLUSTERED 
(
	[document_name_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
