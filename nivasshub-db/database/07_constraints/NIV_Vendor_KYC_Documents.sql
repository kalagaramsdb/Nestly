-- Defaults / foreign keys / check constraints for [dbo].[NIV_Vendor_KYC_Documents]
ALTER TABLE [dbo].[NIV_Vendor_KYC_Documents] ADD  CONSTRAINT [DF_NIV_Vendor_KYC_Documents_status]  DEFAULT ('P') FOR [status]
GO

ALTER TABLE [dbo].[NIV_Vendor_KYC_Documents] ADD  CONSTRAINT [DF_NIV_Vendor_KYC_Documents_uploaded_on]  DEFAULT (getdate()) FOR [uploaded_on]
GO

ALTER TABLE [dbo].[NIV_Vendor_KYC_Documents] ADD  CONSTRAINT [DF_NIV_Vendor_KYC_Documents_is_active]  DEFAULT ('N') FOR [is_active]
GO

ALTER TABLE [dbo].[NIV_Vendor_KYC_Documents]  WITH CHECK ADD  CONSTRAINT [FK_NIV_Vendor_KYC_Documents_Niv_KYC_Document_Master] FOREIGN KEY([document_name_id])
REFERENCES [dbo].[Niv_KYC_Document_Master] ([document_name_id])
GO

ALTER TABLE [dbo].[NIV_Vendor_KYC_Documents] CHECK CONSTRAINT [FK_NIV_Vendor_KYC_Documents_Niv_KYC_Document_Master]
GO

ALTER TABLE [dbo].[NIV_Vendor_KYC_Documents]  WITH CHECK ADD  CONSTRAINT [FK_NIV_Vendor_KYC_Documents_Niv_Vendor] FOREIGN KEY([vendorid])
REFERENCES [dbo].[Niv_Vendor] ([vendor_id])
GO

ALTER TABLE [dbo].[NIV_Vendor_KYC_Documents] CHECK CONSTRAINT [FK_NIV_Vendor_KYC_Documents_Niv_Vendor]
GO
