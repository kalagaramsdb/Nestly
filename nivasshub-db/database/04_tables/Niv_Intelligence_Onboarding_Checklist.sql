/****** Object:  Table [dbo].[Niv_Intelligence_Onboarding_Checklist]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Intelligence_Onboarding_Checklist](
	[onboarding_checklist_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[step_name] [varchar](50) NULL,
	[status] [varchar](20) NULL,
	[completed_at] [datetime] NULL,
 CONSTRAINT [PK_NIv_Intelligence_Onboarding_Checklist] PRIMARY KEY CLUSTERED 
(
	[onboarding_checklist_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
