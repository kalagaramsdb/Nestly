/****** Object:  Table [dbo].[NIV_Staff_Otp_Verifications]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[NIV_Staff_Otp_Verifications](
	[otp_id] [bigint] IDENTITY(1,1) NOT NULL,
	[vendor_id] [bigint] NOT NULL,
	[identifier] [varchar](500) NOT NULL,
	[otp_type] [varchar](50) NOT NULL,
	[otp_hash] [varbinary](128) NOT NULL,
	[is_used] [bit] NOT NULL,
	[attempts] [int] NOT NULL,
	[resend_count] [int] NOT NULL,
	[expires_at] [datetime] NOT NULL,
	[created_on] [datetime] NOT NULL,
 CONSTRAINT [PK_NIV_Staff_Otp_Verifications] PRIMARY KEY CLUSTERED 
(
	[otp_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
