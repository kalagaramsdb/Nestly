-- Defaults / foreign keys / check constraints for [dbo].[Niv_Finance_Ledger_Entries]
ALTER TABLE [dbo].[Niv_Finance_Ledger_Entries]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Ledger_Entries_Niv_Finance_Chart_Of_Accounts] FOREIGN KEY([account_id])
REFERENCES [dbo].[Niv_Finance_Chart_Of_Accounts] ([account_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Ledger_Entries] CHECK CONSTRAINT [FK_Niv_Finance_Ledger_Entries_Niv_Finance_Chart_Of_Accounts]
GO

ALTER TABLE [dbo].[Niv_Finance_Ledger_Entries]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Ledger_Entries_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Ledger_Entries] CHECK CONSTRAINT [FK_Niv_Finance_Ledger_Entries_Niv_Society_Registrations]
GO
