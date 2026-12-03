/****** Object:  Table [dbo].[Niv_Society_Registrations]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Society_Registrations](
	[soc_id] [bigint] IDENTITY(1,1) NOT NULL,
	[address] [varchar](1000) NULL,
	[city] [varchar](100) NULL,
	[state] [varchar](50) NULL,
	[country] [varchar](50) NULL,
	[pincode] [varchar](20) NULL,
	[soc_logo] [text] NULL,
	[subscription_pal] [bigint] NULL,
	[isactive] [varchar](20) NULL,
	[created_on] [datetime] NULL,
	[updated_on] [datetime] NULL,
	[registration_number] [varbinary](max) NULL,
	[rera_number] [varbinary](max) NULL,
	[con_email] [varbinary](max) NULL,
	[con_mobile] [varbinary](max) NULL,
	[society_name] [varbinary](max) NULL,
	[registeredby_id] [bigint] NULL,
	[registeredby_name] [varchar](100) NULL,
	[bylaws_note] [nvarchar](max) NULL,
	[numberof_towers] [bigint] NULL,
	[numberof_units] [bigint] NULL,
	[IsMobileVerified] [varchar](10) NULL,
	[IsMailVerified] [varchar](10) NULL,
 CONSTRAINT [PK_Niv_Society_Registrations] PRIMARY KEY CLUSTERED 
(
	[soc_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
