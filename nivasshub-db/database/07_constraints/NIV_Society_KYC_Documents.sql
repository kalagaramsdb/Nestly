-- Defaults / foreign keys / check constraints for [dbo].[NIV_Society_KYC_Documents]
ALTER TABLE [dbo].[NIV_Society_KYC_Documents]  WITH CHECK ADD  CONSTRAINT [FK_NIV_Society_KYC_Documents_Niv_KYC_Document_Master] FOREIGN KEY([document_name_id])
REFERENCES [dbo].[Niv_KYC_Document_Master] ([document_name_id])
GO

ALTER TABLE [dbo].[NIV_Society_KYC_Documents] CHECK CONSTRAINT [FK_NIV_Society_KYC_Documents_Niv_KYC_Document_Master]
GO

ALTER TABLE [dbo].[NIV_Society_KYC_Documents]  WITH CHECK ADD  CONSTRAINT [FK_NIV_Society_KYC_Documents_Niv_Society_Registrations] FOREIGN KEY([soc_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[NIV_Society_KYC_Documents] CHECK CONSTRAINT [FK_NIV_Society_KYC_Documents_Niv_Society_Registrations]
GO
