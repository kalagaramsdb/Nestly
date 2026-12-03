-- Defaults / foreign keys / check constraints for [dbo].[Niv_Finance_Invoices]
ALTER TABLE [dbo].[Niv_Finance_Invoices]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Invoices_Niv_Finance_Maintenance_Billing_Cycles] FOREIGN KEY([billing_cycle_id])
REFERENCES [dbo].[Niv_Finance_Maintenance_Billing_Cycles] ([maintenance_billing_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Invoices] CHECK CONSTRAINT [FK_Niv_Finance_Invoices_Niv_Finance_Maintenance_Billing_Cycles]
GO

ALTER TABLE [dbo].[Niv_Finance_Invoices]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Invoices_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Invoices] CHECK CONSTRAINT [FK_Niv_Finance_Invoices_Niv_Residents]
GO

ALTER TABLE [dbo].[Niv_Finance_Invoices]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Invoices_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Invoices] CHECK CONSTRAINT [FK_Niv_Finance_Invoices_Niv_Society_Registrations]
GO

ALTER TABLE [dbo].[Niv_Finance_Invoices]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Invoices_Niv_Units] FOREIGN KEY([unit_id])
REFERENCES [dbo].[Niv_Units] ([units_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Invoices] CHECK CONSTRAINT [FK_Niv_Finance_Invoices_Niv_Units]
GO
