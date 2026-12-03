/****** Object:  Table [dbo].[Niv_Otp_Verifications]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Otp_Verifications](
	[otp_id] [bigint] IDENTITY(1,1) NOT NULL,
	[user_id] [bigint] NULL,
	[identifier] [varchar](500) NULL,
	[otp_type] [varchar](50) NULL,
	[is_used] [bigint] NULL,
	[attempts] [bigint] NULL,
	[expires_at] [datetime] NULL,
	[created_on] [datetime] NULL,
	[otp_hash] [varbinary](max) NULL,
	[resend_count] [int] NOT NULL,
 CONSTRAINT [PK_Niv_Otp_Verifications] PRIMARY KEY CLUSTERED 
(
	[otp_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
