-- Defaults / foreign keys / check constraints for [dbo].[Niv_Finance_Expenses]
ALTER TABLE [dbo].[Niv_Finance_Expenses]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Expenses_Niv_Finance_Expense_Categories] FOREIGN KEY([category_id])
REFERENCES [dbo].[Niv_Finance_Expense_Categories] ([expense_categories_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Expenses] CHECK CONSTRAINT [FK_Niv_Finance_Expenses_Niv_Finance_Expense_Categories]
GO

ALTER TABLE [dbo].[Niv_Finance_Expenses]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Expenses_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Expenses] CHECK CONSTRAINT [FK_Niv_Finance_Expenses_Niv_Society_Registrations]
GO

ALTER TABLE [dbo].[Niv_Finance_Expenses]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Expenses_Niv_Vendor] FOREIGN KEY([vendor_id])
REFERENCES [dbo].[Niv_Vendor] ([vendor_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Expenses] CHECK CONSTRAINT [FK_Niv_Finance_Expenses_Niv_Vendor]
GO
