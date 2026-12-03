-- Defaults / foreign keys / check constraints for [dbo].[Niv_Aminities_List]
ALTER TABLE [dbo].[Niv_Aminities_List]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Aminities_List_Niv_Society_Registrations] FOREIGN KEY([soc_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
ON UPDATE CASCADE
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Aminities_List] CHECK CONSTRAINT [FK_Niv_Aminities_List_Niv_Society_Registrations]
GO
