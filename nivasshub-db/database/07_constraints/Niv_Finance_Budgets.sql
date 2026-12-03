-- Defaults / foreign keys / check constraints for [dbo].[Niv_Finance_Budgets]
ALTER TABLE [dbo].[Niv_Finance_Budgets]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Budgets_Niv_Finance_Expense_Categories] FOREIGN KEY([category_id])
REFERENCES [dbo].[Niv_Finance_Expense_Categories] ([expense_categories_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Budgets] CHECK CONSTRAINT [FK_Niv_Finance_Budgets_Niv_Finance_Expense_Categories]
GO

ALTER TABLE [dbo].[Niv_Finance_Budgets]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Budgets_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Budgets] CHECK CONSTRAINT [FK_Niv_Finance_Budgets_Niv_Society_Registrations]
GO
