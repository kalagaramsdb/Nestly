-- Defaults / foreign keys / check constraints for [dbo].[Niv_Operations_Smart_Locker]
ALTER TABLE [dbo].[Niv_Operations_Smart_Locker]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Smart_Locker_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Operations_Smart_Locker] CHECK CONSTRAINT [FK_Niv_Operations_Smart_Locker_Niv_Society_Registrations]
GO
