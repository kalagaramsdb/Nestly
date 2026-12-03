-- Defaults / foreign keys / check constraints for [dbo].[Niv_Finance_Payment_Reminders]
ALTER TABLE [dbo].[Niv_Finance_Payment_Reminders]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Payment_Reminders_Niv_Finance_Invoices] FOREIGN KEY([invoice_id])
REFERENCES [dbo].[Niv_Finance_Invoices] ([invoice_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Payment_Reminders] CHECK CONSTRAINT [FK_Niv_Finance_Payment_Reminders_Niv_Finance_Invoices]
GO
