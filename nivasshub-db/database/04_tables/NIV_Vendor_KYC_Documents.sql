/****** Object:  Table [dbo].[NIV_Vendor_KYC_Documents]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[NIV_Vendor_KYC_Documents](
	[KYC_doc_id] [bigint] IDENTITY(1,1) NOT NULL,
	[vendorid] [bigint] NOT NULL,
	[user_type] [varchar](10) NOT NULL,
	[soc_id] [bigint] NULL,
	[document_name_id] [bigint] NULL,
	[version] [varchar](10) NULL,
	[status] [varchar](10) NULL,
	[reject_reason] [text] NULL,
	[uploaded_on] [datetime] NULL,
	[reviewed_on] [datetime] NULL,
	[approved_on] [datetime] NULL,
	[updated_on] [datetime] NULL,
	[approved_by] [bigint] NULL,
	[approver_name] [varchar](100) NULL,
	[is_active] [varchar](10) NULL,
	[document_url] [varbinary](max) NULL,
 CONSTRAINT [PK_NIV_Vendor_KYC_Documents] PRIMARY KEY CLUSTERED 
(
	[KYC_doc_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
