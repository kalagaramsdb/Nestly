-- Defaults / foreign keys / check constraints for [dbo].[Niv_Finance_Payments]
ALTER TABLE [dbo].[Niv_Finance_Payments]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Payments_Niv_Finance_Invoices] FOREIGN KEY([invoice_id])
REFERENCES [dbo].[Niv_Finance_Invoices] ([invoice_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Payments] CHECK CONSTRAINT [FK_Niv_Finance_Payments_Niv_Finance_Invoices]
GO

ALTER TABLE [dbo].[Niv_Finance_Payments]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Payments_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Payments] CHECK CONSTRAINT [FK_Niv_Finance_Payments_Niv_Residents]
GO

ALTER TABLE [dbo].[Niv_Finance_Payments]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Payments_Niv_Units] FOREIGN KEY([unit_id])
REFERENCES [dbo].[Niv_Units] ([units_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Payments] CHECK CONSTRAINT [FK_Niv_Finance_Payments_Niv_Units]
GO
