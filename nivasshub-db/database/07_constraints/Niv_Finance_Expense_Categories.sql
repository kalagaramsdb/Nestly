-- Defaults / foreign keys / check constraints for [dbo].[Niv_Finance_Expense_Categories]
ALTER TABLE [dbo].[Niv_Finance_Expense_Categories]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Expense_Categories_Niv_Society_Registrations] FOREIGN KEY([expense_categories_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Expense_Categories] CHECK CONSTRAINT [FK_Niv_Finance_Expense_Categories_Niv_Society_Registrations]
GO
