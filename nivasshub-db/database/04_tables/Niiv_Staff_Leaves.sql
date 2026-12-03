/****** Object:  Table [dbo].[Niiv_Staff_Leaves]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niiv_Staff_Leaves](
	[leave_id] [bigint] IDENTITY(1,1) NOT NULL,
	[staff_id] [bigint] NULL,
	[leave_type] [varchar](30) NULL,
	[from_date] [date] NULL,
	[to_date] [date] NULL,
	[reason] [text] NULL,
	[approaved_by] [varchar](500) NULL,
	[status] [varchar](20) NULL,
 CONSTRAINT [PK_Niiv_Staff_Leaves] PRIMARY KEY CLUSTERED 
(
	[leave_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
