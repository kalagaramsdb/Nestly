-- Defaults / foreign keys / check constraints for [dbo].[Niv_Operations_Visitors_Pre_Approvals_Domestic_Help]
ALTER TABLE [dbo].[Niv_Operations_Visitors_Pre_Approvals_Domestic_Help] ADD  CONSTRAINT [DF_Niv_Ops_Visitors_Pre_Appr_Domestic_Help_expected_time]  DEFAULT ('00:00:00') FOR [expected_time]
GO

ALTER TABLE [dbo].[Niv_Operations_Visitors_Pre_Approvals_Domestic_Help] ADD  CONSTRAINT [DF_Niv_Ops_Visitors_Pre_Appr_Domestic_Help_status]  DEFAULT ('Pending') FOR [status]
GO

ALTER TABLE [dbo].[Niv_Operations_Visitors_Pre_Approvals_Domestic_Help] ADD  CONSTRAINT [DF_Niv_Ops_Visitors_Pre_Appr_Domestic_Help_created_on]  DEFAULT (getdate()) FOR [created_on]
GO

ALTER TABLE [dbo].[Niv_Operations_Visitors_Pre_Approvals_Domestic_Help]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Visitors_Pre_Approvals_Domestic_Help_Niv_Operations_Visitor_Categories] FOREIGN KEY([cat_id])
REFERENCES [dbo].[Niv_Operations_Visitor_Categories] ([cat_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Visitors_Pre_Approvals_Domestic_Help] CHECK CONSTRAINT [FK_Niv_Operations_Visitors_Pre_Approvals_Domestic_Help_Niv_Operations_Visitor_Categories]
GO

ALTER TABLE [dbo].[Niv_Operations_Visitors_Pre_Approvals_Domestic_Help]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Visitors_Pre_Approvals_Domestic_Help_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Operations_Visitors_Pre_Approvals_Domestic_Help] CHECK CONSTRAINT [FK_Niv_Operations_Visitors_Pre_Approvals_Domestic_Help_Niv_Residents]
GO
