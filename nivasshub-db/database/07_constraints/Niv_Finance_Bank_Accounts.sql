-- Defaults / foreign keys / check constraints for [dbo].[Niv_Finance_Bank_Accounts]
ALTER TABLE [dbo].[Niv_Finance_Bank_Accounts]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Bank_Accounts_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Bank_Accounts] CHECK CONSTRAINT [FK_Niv_Finance_Bank_Accounts_Niv_Society_Registrations]
GO
