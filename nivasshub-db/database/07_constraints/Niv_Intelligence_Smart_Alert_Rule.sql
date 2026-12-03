-- Defaults / foreign keys / check constraints for [dbo].[Niv_Intelligence_Smart_Alert_Rule]
ALTER TABLE [dbo].[Niv_Intelligence_Smart_Alert_Rule]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Intelligence_Smart_Alert_Rule_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Intelligence_Smart_Alert_Rule] CHECK CONSTRAINT [FK_Niv_Intelligence_Smart_Alert_Rule_Niv_Society_Registrations]
GO
