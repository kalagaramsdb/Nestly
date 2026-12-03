/****** Object:  Table [dbo].[NIV_Vendor_MPIN_Details]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[NIV_Vendor_MPIN_Details](
	[vendor_mpin_id] [bigint] IDENTITY(1,1) NOT NULL,
	[vendorid] [bigint] NOT NULL,
	[mpin] [varbinary](max) NULL,
	[isactive] [varchar](10) NULL,
	[failed_attempts] [int] NULL,
	[locked_untill] [datetime] NULL,
	[created_on] [datetime] NULL,
	[updated_on] [datetime] NULL,
	[created_by] [bigint] NULL,
	[updated_by] [bigint] NULL,
 CONSTRAINT [PK_NIV_Vendor_MPIN_Details] PRIMARY KEY CLUSTERED 
(
	[vendor_mpin_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY] TEXTIMAGE_ON [PRIMARY]
GO
