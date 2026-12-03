/****** Object:  Index [IX_otp_lookup]    Script Date: 12/3/2026 9:34:52 PM ******/
CREATE NONCLUSTERED INDEX [IX_otp_lookup] ON [dbo].[NIV_Guard_Otp_Verifications]
(
	[vendor_id] ASC,
	[identifier] ASC,
	[otp_type] ASC,
	[is_used] ASC,
	[expires_at] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, SORT_IN_TEMPDB = OFF, DROP_EXISTING = OFF, ONLINE = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
GO
SET ANSI_PADDING ON
GO
