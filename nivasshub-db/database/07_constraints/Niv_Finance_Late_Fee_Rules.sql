-- Defaults / foreign keys / check constraints for [dbo].[Niv_Finance_Late_Fee_Rules]
ALTER TABLE [dbo].[Niv_Finance_Late_Fee_Rules]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Late_Fee_Rules_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Late_Fee_Rules] CHECK CONSTRAINT [FK_Niv_Finance_Late_Fee_Rules_Niv_Society_Registrations]
GO
