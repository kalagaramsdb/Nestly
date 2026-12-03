/****** Object:  Table [dbo].[Niv_Operations_Smart_Locker]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Operations_Smart_Locker](
	[locker_id] [bigint] NOT NULL,
	[society_id] [bigint] NOT NULL,
	[locker_code] [varchar](20) NOT NULL,
	[location] [varchar](150) NULL,
	[size] [varchar](20) NULL,
	[status] [varchar](20) NULL,
 CONSTRAINT [PK_Niv_Operations_Smart_Locker] PRIMARY KEY CLUSTERED 
(
	[locker_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
