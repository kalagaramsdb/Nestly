-- Defaults / foreign keys / check constraints for [dbo].[Niv_Finance_Journal_Vouchers]
ALTER TABLE [dbo].[Niv_Finance_Journal_Vouchers]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Journal_Vouchers_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Journal_Vouchers] CHECK CONSTRAINT [FK_Niv_Finance_Journal_Vouchers_Niv_Society_Registrations]
GO
