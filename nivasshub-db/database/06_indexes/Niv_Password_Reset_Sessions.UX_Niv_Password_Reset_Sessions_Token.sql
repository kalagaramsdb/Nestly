/****** Object:  Index [UX_Niv_Password_Reset_Sessions_Token]    Script Date: 12/3/2026 9:34:52 PM ******/
CREATE UNIQUE NONCLUSTERED INDEX [UX_Niv_Password_Reset_Sessions_Token] ON [dbo].[Niv_Password_Reset_Sessions]
(
	[reset_token] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, SORT_IN_TEMPDB = OFF, IGNORE_DUP_KEY = OFF, DROP_EXISTING = OFF, ONLINE = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
GO
