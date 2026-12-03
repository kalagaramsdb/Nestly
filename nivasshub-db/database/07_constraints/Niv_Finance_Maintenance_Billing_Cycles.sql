-- Defaults / foreign keys / check constraints for [dbo].[Niv_Finance_Maintenance_Billing_Cycles]
ALTER TABLE [dbo].[Niv_Finance_Maintenance_Billing_Cycles]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Maintenance_Billing_Cycles_Niv_Society_Registrations1] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Maintenance_Billing_Cycles] CHECK CONSTRAINT [FK_Niv_Finance_Maintenance_Billing_Cycles_Niv_Society_Registrations1]
GO
