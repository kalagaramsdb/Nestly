-- Defaults / foreign keys / check constraints for [dbo].[Niv_Subscription_Invoices]
ALTER TABLE [dbo].[Niv_Subscription_Invoices]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Subscription_Invoices_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Subscription_Invoices] CHECK CONSTRAINT [FK_Niv_Subscription_Invoices_Niv_Society_Registrations]
GO

ALTER TABLE [dbo].[Niv_Subscription_Invoices]  WITH CHECK ADD  CONSTRAINT [CK_Niv_Subscription_Invoices_Status] CHECK  (([status]='R' OR [status]='C' OR [status]='F' OR [status]='PA' OR [status]='P'))
GO

ALTER TABLE [dbo].[Niv_Subscription_Invoices] CHECK CONSTRAINT [CK_Niv_Subscription_Invoices_Status]
GO
