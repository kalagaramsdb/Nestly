-- Defaults / foreign keys / check constraints for [dbo].[NIV_User_KYC_Documents]
ALTER TABLE [dbo].[NIV_User_KYC_Documents] ADD  CONSTRAINT [DF_KYC_documents_status]  DEFAULT ('P') FOR [status]
GO

ALTER TABLE [dbo].[NIV_User_KYC_Documents] ADD  CONSTRAINT [DF_KYC_documents_uploaded_on]  DEFAULT (getdate()) FOR [uploaded_on]
GO

ALTER TABLE [dbo].[NIV_User_KYC_Documents] ADD  CONSTRAINT [DF_KYC_documents_is_active]  DEFAULT ('N') FOR [is_active]
GO

ALTER TABLE [dbo].[NIV_User_KYC_Documents]  WITH CHECK ADD  CONSTRAINT [FK_KYC_documents_users] FOREIGN KEY([user_id])
REFERENCES [dbo].[Niv_Users] ([id])
GO

ALTER TABLE [dbo].[NIV_User_KYC_Documents] CHECK CONSTRAINT [FK_KYC_documents_users]
GO

ALTER TABLE [dbo].[NIV_User_KYC_Documents]  WITH CHECK ADD  CONSTRAINT [CK_KYC_documents_status] CHECK  (([status] IS NULL OR ([status]='R' OR [status]='A' OR [status]='IR' OR [status]='P')))
GO

ALTER TABLE [dbo].[NIV_User_KYC_Documents] CHECK CONSTRAINT [CK_KYC_documents_status]
GO

ALTER TABLE [dbo].[NIV_User_KYC_Documents]  WITH CHECK ADD  CONSTRAINT [CK_KYC_documents_user_type] CHECK  (([user_type]='R' OR [user_type]='U' OR [user_type]='T'))
GO

ALTER TABLE [dbo].[NIV_User_KYC_Documents] CHECK CONSTRAINT [CK_KYC_documents_user_type]
GO
