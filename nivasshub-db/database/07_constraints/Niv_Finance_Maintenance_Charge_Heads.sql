-- Defaults / foreign keys / check constraints for [dbo].[Niv_Finance_Maintenance_Charge_Heads]
ALTER TABLE [dbo].[Niv_Finance_Maintenance_Charge_Heads]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Maintenance_Charge_Heads_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Maintenance_Charge_Heads] CHECK CONSTRAINT [FK_Niv_Finance_Maintenance_Charge_Heads_Niv_Society_Registrations]
GO
