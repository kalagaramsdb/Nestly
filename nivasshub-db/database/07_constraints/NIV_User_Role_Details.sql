-- Defaults / foreign keys / check constraints for [dbo].[NIV_User_Role_Details]
ALTER TABLE [dbo].[NIV_User_Role_Details]  WITH CHECK ADD  CONSTRAINT [FK_NIV_User_Role_Details_NIV_Sub_Roles] FOREIGN KEY([sub_role_id])
REFERENCES [dbo].[NIV_Sub_Roles] ([sub_role_id])
GO

ALTER TABLE [dbo].[NIV_User_Role_Details] CHECK CONSTRAINT [FK_NIV_User_Role_Details_NIV_Sub_Roles]
GO
