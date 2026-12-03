/****** Object:  Index [idx_niv_society_tokens_society_id]    Script Date: 12/3/2026 9:34:52 PM ******/
CREATE NONCLUSTERED INDEX [idx_niv_society_tokens_society_id] ON [dbo].[Niv_Society_Tokens]
(
	[society_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, SORT_IN_TEMPDB = OFF, DROP_EXISTING = OFF, ONLINE = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
GO
SET ANSI_PADDING ON
GO
