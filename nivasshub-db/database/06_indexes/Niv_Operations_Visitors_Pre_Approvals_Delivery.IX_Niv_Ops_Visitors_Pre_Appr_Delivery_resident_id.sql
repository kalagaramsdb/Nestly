/****** Object:  Index [IX_Niv_Ops_Visitors_Pre_Appr_Delivery_resident_id]    Script Date: 12/3/2026 9:34:52 PM ******/
CREATE NONCLUSTERED INDEX [IX_Niv_Ops_Visitors_Pre_Appr_Delivery_resident_id] ON [dbo].[Niv_Operations_Visitors_Pre_Approvals_Delivery]
(
	[resident_id] ASC
)WITH (PAD_INDEX = OFF, STATISTICS_NORECOMPUTE = OFF, SORT_IN_TEMPDB = OFF, DROP_EXISTING = OFF, ONLINE = OFF, ALLOW_ROW_LOCKS = ON, ALLOW_PAGE_LOCKS = ON, OPTIMIZE_FOR_SEQUENTIAL_KEY = OFF) ON [PRIMARY]
GO
