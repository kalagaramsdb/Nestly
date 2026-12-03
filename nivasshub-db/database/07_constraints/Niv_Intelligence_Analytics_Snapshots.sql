-- Defaults / foreign keys / check constraints for [dbo].[Niv_Intelligence_Analytics_Snapshots]
ALTER TABLE [dbo].[Niv_Intelligence_Analytics_Snapshots]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Intelligence_Analytics_Snapshots_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Intelligence_Analytics_Snapshots] CHECK CONSTRAINT [FK_Niv_Intelligence_Analytics_Snapshots_Niv_Society_Registrations]
GO
