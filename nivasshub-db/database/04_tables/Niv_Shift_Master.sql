/****** Object:  Table [dbo].[Niv_Shift_Master]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Shift_Master](
	[shift_id] [bigint] IDENTITY(1,1) NOT NULL,
	[society_id] [bigint] NOT NULL,
	[shift_name] [varchar](50) NULL,
	[start_time] [time](7) NULL,
	[end_time] [time](7) NULL,
	[created_on] [datetime] NULL,
	[updated_on] [datetime] NULL,
	[status] [char](1) NULL,
 CONSTRAINT [PK_Niv_Shift_Master] PRIMARY KEY CLUSTERED 
(
	[shift_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
