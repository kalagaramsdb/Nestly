/****** Object:  Table [dbo].[Niv_Community_Sos_Escalation_Contacts]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Community_Sos_Escalation_Contacts](
	[sos_escalation_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[alert_type] [varchar](20) NULL,
	[contact_name] [varchar](100) NULL,
	[contact_phone] [varchar](20) NULL,
	[contact_type] [varchar](20) NULL,
	[priority_order] [int] NULL,
 CONSTRAINT [PK_Niv_Community_Sos_Escalation_Contacts] PRIMARY KEY CLUSTERED 
(
	[sos_escalation_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
