/****** Object:  Table [dbo].[Niv_Emergency_Contact]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Emergency_Contact](
	[emergency_contact_id] [bigint] NOT NULL,
	[resident_id] [bigint] NOT NULL,
	[name] [varchar](100) NULL,
	[phone] [varchar](20) NULL,
	[relationship] [varchar](50) NULL,
	[created_on] [varchar](50) NULL,
	[update_on] [varchar](50) NULL,
	[isactive] [varchar](10) NULL,
 CONSTRAINT [PK_Niv_Emergency_Contact] PRIMARY KEY CLUSTERED 
(
	[emergency_contact_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
