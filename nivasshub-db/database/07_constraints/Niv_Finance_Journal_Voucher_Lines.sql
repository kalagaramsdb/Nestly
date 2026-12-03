-- Defaults / foreign keys / check constraints for [dbo].[Niv_Finance_Journal_Voucher_Lines]
ALTER TABLE [dbo].[Niv_Finance_Journal_Voucher_Lines]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Journal_Voucher_Lines_Niv_Finance_Chart_Of_Accounts] FOREIGN KEY([account_id])
REFERENCES [dbo].[Niv_Finance_Chart_Of_Accounts] ([account_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Journal_Voucher_Lines] CHECK CONSTRAINT [FK_Niv_Finance_Journal_Voucher_Lines_Niv_Finance_Chart_Of_Accounts]
GO

ALTER TABLE [dbo].[Niv_Finance_Journal_Voucher_Lines]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Journal_Voucher_Lines_Niv_Finance_Journal_Vouchers] FOREIGN KEY([voucher_id])
REFERENCES [dbo].[Niv_Finance_Journal_Vouchers] ([journal_vouchers_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Journal_Voucher_Lines] CHECK CONSTRAINT [FK_Niv_Finance_Journal_Voucher_Lines_Niv_Finance_Journal_Vouchers]
GO
