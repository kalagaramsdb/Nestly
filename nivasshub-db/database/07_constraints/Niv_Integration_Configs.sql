-- Defaults / foreign keys / check constraints for [dbo].[Niv_Integration_Configs]
ALTER TABLE [dbo].[Niv_Integration_Configs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Integration_Configs_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Integration_Configs] CHECK CONSTRAINT [FK_Niv_Integration_Configs_Niv_Society_Registrations]
GO
