-- Defaults / foreign keys / check constraints for [dbo].[Niv_Operations_Frequest_Visitors]
ALTER TABLE [dbo].[Niv_Operations_Frequest_Visitors]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Frequest_Visitors_Niv_Operations_Visitors] FOREIGN KEY([visitor_id])
REFERENCES [dbo].[Niv_Operations_Visitors] ([visitor_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Frequest_Visitors] CHECK CONSTRAINT [FK_Niv_Operations_Frequest_Visitors_Niv_Operations_Visitors]
GO

ALTER TABLE [dbo].[Niv_Operations_Frequest_Visitors]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Frequest_Visitors_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Frequest_Visitors] CHECK CONSTRAINT [FK_Niv_Operations_Frequest_Visitors_Niv_Residents]
GO
