/****** Object:  Table [dbo].[Niv_Operations_Access_Credential]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Operations_Access_Credential](
	[access_credential_id] [bigint] NOT NULL,
	[resident_id] [bigint] NOT NULL,
	[staff_id] [bigint] NOT NULL,
	[credential_type] [varchar](20) NULL,
	[credential_value] [text] NULL,
	[issued_at] [datetime] NULL,
	[expiry_at] [datetime] NULL,
	[status] [varchar](20) NULL,
 CONSTRAINT [PK_Niv_Operations_Access_Credential] PRIMARY KEY CLUSTERED 
(
	[access_credential_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
