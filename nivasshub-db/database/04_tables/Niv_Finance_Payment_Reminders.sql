/****** Object:  Table [dbo].[Niv_Finance_Payment_Reminders]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[Niv_Finance_Payment_Reminders](
	[payment_reminder_id] [bigint] IDENTITY(1,1) NOT NULL,
	[invoice_id] [bigint] NOT NULL,
	[reminder_type] [varchar](20) NULL,
	[scheduled_at] [datetime] NULL,
	[sent_at] [datetime] NULL,
	[status] [varchar](20) NULL,
 CONSTRAINT [PK_Niv_Finance_Payment_Reminders] PRIMARY KEY CLUSTERED 
(
	[payment_reminder_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, IGNORE_DUP_KEY = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
) ON [PRIMARY]
GO
