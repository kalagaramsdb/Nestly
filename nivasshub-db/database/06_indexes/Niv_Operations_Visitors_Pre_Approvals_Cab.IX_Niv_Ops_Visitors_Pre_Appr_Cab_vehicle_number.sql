/****** Object:  Index [IX_Niv_Ops_Visitors_Pre_Appr_Cab_vehicle_number]    Script Date: 12/3/2026 9:34:52 PM ******/
CREATE NONCLUSTERED INDEX [IX_Niv_Ops_Visitors_Pre_Appr_Cab_vehicle_number] ON [dbo].[Niv_Operations_Visitors_Pre_Approvals_Cab]
(
	[vehicle_number] ASC,
	[expected_date] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, SORT_IN_TEMPDB = OFF, DROP_EXISTING = OFF, ONLINE = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
GO
