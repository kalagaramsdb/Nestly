-- Defaults / foreign keys / check constraints for [dbo].[NIV_User_Registration_Token]
ALTER TABLE [dbo].[NIV_User_Registration_Token]  WITH CHECK ADD  CONSTRAINT [FK_NIV_User_Registration_Token_Niv_Users] FOREIGN KEY([uid])
REFERENCES [dbo].[Niv_Users] ([id])
GO

ALTER TABLE [dbo].[NIV_User_Registration_Token] CHECK CONSTRAINT [FK_NIV_User_Registration_Token_Niv_Users]
GO
