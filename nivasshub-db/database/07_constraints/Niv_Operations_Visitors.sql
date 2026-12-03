-- Defaults / foreign keys / check constraints for [dbo].[Niv_Operations_Visitors]
ALTER TABLE [dbo].[Niv_Operations_Visitors]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Visitors_Niv_Operations_Visitor_Categories] FOREIGN KEY([cat_id])
REFERENCES [dbo].[Niv_Operations_Visitor_Categories] ([cat_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Visitors] CHECK CONSTRAINT [FK_Niv_Operations_Visitors_Niv_Operations_Visitor_Categories]
GO

ALTER TABLE [dbo].[Niv_Operations_Visitors]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Visitors_Niv_Operations_Visitors] FOREIGN KEY([visitor_id])
REFERENCES [dbo].[Niv_Operations_Visitors] ([visitor_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Visitors] CHECK CONSTRAINT [FK_Niv_Operations_Visitors_Niv_Operations_Visitors]
GO

ALTER TABLE [dbo].[Niv_Operations_Visitors]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Visitors_Niv_Operations_Visitors1] FOREIGN KEY([visitor_id])
REFERENCES [dbo].[Niv_Operations_Visitors] ([visitor_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Visitors] CHECK CONSTRAINT [FK_Niv_Operations_Visitors_Niv_Operations_Visitors1]
GO

ALTER TABLE [dbo].[Niv_Operations_Visitors]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Visitors_Niv_Society_Registrations] FOREIGN KEY([soc_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Operations_Visitors] CHECK CONSTRAINT [FK_Niv_Operations_Visitors_Niv_Society_Registrations]
GO
