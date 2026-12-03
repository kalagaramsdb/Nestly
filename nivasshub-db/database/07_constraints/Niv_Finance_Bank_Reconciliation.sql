-- Defaults / foreign keys / check constraints for [dbo].[Niv_Finance_Bank_Reconciliation]
ALTER TABLE [dbo].[Niv_Finance_Bank_Reconciliation]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Bank_Reconciliation_Niv_Finance_Bank_Accounts] FOREIGN KEY([bank_account_id])
REFERENCES [dbo].[Niv_Finance_Bank_Accounts] ([bank_accounts_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Bank_Reconciliation] CHECK CONSTRAINT [FK_Niv_Finance_Bank_Reconciliation_Niv_Finance_Bank_Accounts]
GO
