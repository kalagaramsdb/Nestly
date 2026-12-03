-- Defaults / foreign keys / check constraints for [dbo].[NIV_Guard_Registration_Token]
ALTER TABLE [dbo].[NIV_Guard_Registration_Token]  WITH CHECK ADD  CONSTRAINT [FK_NIV_Guard_Registration_Token_Niv_Users] FOREIGN KEY([vid])
REFERENCES [dbo].[Niv_Vendor] ([vendor_id])
GO

ALTER TABLE [dbo].[NIV_Guard_Registration_Token] CHECK CONSTRAINT [FK_NIV_Guard_Registration_Token_Niv_Users]
GO
