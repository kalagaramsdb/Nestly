/****** Object:  Table [dbo].[Niv_Intelligence_Society_Leads]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Intelligence_Society_Leads](
	[society_lead_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_name] [varchar](150) NOT NULL,
	[contact_person] [varchar](100) NULL,
	[phone] [varchar](20) NULL,
	[email] [varchar](150) NULL,
	[city] [varchar](100) NULL,
	[total_units] [int] NULL,
	[source] [varchar](30) NULL,
	[assigned_to] [varchar](500) NULL,
	[status] [varchar](20) NULL,
	[created_at] [datetime] NULL,
 CONSTRAINT [PK_Niv_Intelligence_Society_Leads] PRIMARY KEY CLUSTERED 
(
	[society_lead_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
