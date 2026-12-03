-- Defaults / foreign keys / check constraints for [dbo].[Niv_Emergency_Contact]
ALTER TABLE [dbo].[Niv_Emergency_Contact]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Emergency_Contact_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Emergency_Contact] CHECK CONSTRAINT [FK_Niv_Emergency_Contact_Niv_Residents]
GO
