-- Defaults / foreign keys / check constraints for [dbo].[Niv_Gate_Details]
ALTER TABLE [dbo].[Niv_Gate_Details]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Gate_Details_Niv_Society_Registrations] FOREIGN KEY([soc_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Gate_Details] CHECK CONSTRAINT [FK_Niv_Gate_Details_Niv_Society_Registrations]
GO
