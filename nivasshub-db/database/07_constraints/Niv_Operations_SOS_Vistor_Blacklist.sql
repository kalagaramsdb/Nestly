-- Defaults / foreign keys / check constraints for [dbo].[Niv_Operations_SOS_Vistor_Blacklist]
ALTER TABLE [dbo].[Niv_Operations_SOS_Vistor_Blacklist]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_SOS_Vistor_Blacklist_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Operations_SOS_Vistor_Blacklist] CHECK CONSTRAINT [FK_Niv_Operations_SOS_Vistor_Blacklist_Niv_Society_Registrations]
GO
