/****** Object:  Index [IX_Niv_Vehicle_Brand_Master_Active]    Script Date: 12/3/2026 9:34:52 PM ******/
CREATE NONCLUSTERED INDEX [IX_Niv_Vehicle_Brand_Master_Active] ON [dbo].[Niv_Vehicle_Brand_Master]
(
	[isactive] ASC,
	[vehicle_type] ASC
)
INCLUDE([vehicle_brand]) WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, SORT_IN_TEMPDB = OFF, DROP_EXISTING = OFF, ONLINE = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
GO
