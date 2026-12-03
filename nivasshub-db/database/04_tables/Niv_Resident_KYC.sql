/****** Object:  Table [dbo].[Niv_Resident_KYC]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Resident_KYC](
	[resident_kyc_id] [varchar](150) NOT NULL,
	[resident_id] [bigint] NOT NULL,
	[doc_type] [varchar](50) NULL,
	[doc_number] [varchar](50) NULL,
	[doc_front_url] [text] NULL,
	[doc_back_url] [text] NULL,
	[verify_status] [varchar](10) NULL,
	[verified_by] [varchar](500) NULL,
	[verified_on] [datetime] NULL,
	[uploaded_on] [datetime] NULL,
	[updated_on] [datetime] NULL,
 CONSTRAINT [PK_Niv_Resident_KYC] PRIMARY KEY CLUSTERED 
(
	[resident_kyc_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
