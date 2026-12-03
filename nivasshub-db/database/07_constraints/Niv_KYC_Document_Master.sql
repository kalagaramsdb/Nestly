-- Defaults / foreign keys / check constraints for [dbo].[Niv_KYC_Document_Master]
ALTER TABLE [dbo].[Niv_KYC_Document_Master]  WITH CHECK ADD  CONSTRAINT [FK_Niv_KYC_Document_Master_Niv_Admin_Users] FOREIGN KEY([updated_by])
REFERENCES [dbo].[Niv_Admin_Users] ([admin_user_id])
GO

ALTER TABLE [dbo].[Niv_KYC_Document_Master] CHECK CONSTRAINT [FK_Niv_KYC_Document_Master_Niv_Admin_Users]
GO
