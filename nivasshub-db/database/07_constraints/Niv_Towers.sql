-- Defaults / foreign keys / check constraints for [dbo].[Niv_Towers]
ALTER TABLE [dbo].[Niv_Towers]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Towers_Niv_Society_Registrations] FOREIGN KEY([soc_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Towers] CHECK CONSTRAINT [FK_Niv_Towers_Niv_Society_Registrations]
GO
