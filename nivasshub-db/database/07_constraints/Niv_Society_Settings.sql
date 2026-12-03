-- Defaults / foreign keys / check constraints for [dbo].[Niv_Society_Settings]
ALTER TABLE [dbo].[Niv_Society_Settings]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Society_Settings_Niv_Society_Registrations] FOREIGN KEY([soc_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
ON UPDATE CASCADE
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Society_Settings] CHECK CONSTRAINT [FK_Niv_Society_Settings_Niv_Society_Registrations]
GO
