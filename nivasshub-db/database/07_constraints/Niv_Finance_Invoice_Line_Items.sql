-- Defaults / foreign keys / check constraints for [dbo].[Niv_Finance_Invoice_Line_Items]
ALTER TABLE [dbo].[Niv_Finance_Invoice_Line_Items]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Invoice_Line_Items_Niv_Finance_Invoices] FOREIGN KEY([invoice_id])
REFERENCES [dbo].[Niv_Finance_Invoices] ([invoice_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Invoice_Line_Items] CHECK CONSTRAINT [FK_Niv_Finance_Invoice_Line_Items_Niv_Finance_Invoices]
GO

ALTER TABLE [dbo].[Niv_Finance_Invoice_Line_Items]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Invoice_Line_Items_Niv_Finance_Maintenance_Charge_Heads] FOREIGN KEY([charge_head_id])
REFERENCES [dbo].[Niv_Finance_Maintenance_Charge_Heads] ([maintenance_charge_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Invoice_Line_Items] CHECK CONSTRAINT [FK_Niv_Finance_Invoice_Line_Items_Niv_Finance_Maintenance_Charge_Heads]
GO
