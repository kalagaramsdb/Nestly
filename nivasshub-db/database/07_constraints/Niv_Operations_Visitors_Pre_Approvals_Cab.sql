-- Defaults / foreign keys / check constraints for [dbo].[Niv_Operations_Visitors_Pre_Approvals_Cab]
ALTER TABLE [dbo].[Niv_Operations_Visitors_Pre_Approvals_Cab] ADD  CONSTRAINT [DF_Niv_Ops_Visitors_Pre_Appr_Cab_expected_time]  DEFAULT ('00:00:00') FOR [expected_time]
GO

ALTER TABLE [dbo].[Niv_Operations_Visitors_Pre_Approvals_Cab] ADD  CONSTRAINT [DF_Niv_Ops_Visitors_Pre_Appr_Cab_created_on]  DEFAULT (getdate()) FOR [created_on]
GO

ALTER TABLE [dbo].[Niv_Operations_Visitors_Pre_Approvals_Cab]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Visitors_Pre_Approvals_Cab_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Operations_Visitors_Pre_Approvals_Cab] CHECK CONSTRAINT [FK_Niv_Operations_Visitors_Pre_Approvals_Cab_Niv_Residents]
GO
