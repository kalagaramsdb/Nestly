-- Defaults / foreign keys / check constraints for [dbo].[NIV_Sub_Role_Categories]
ALTER TABLE [dbo].[NIV_Sub_Role_Categories]  WITH CHECK ADD  CONSTRAINT [FK_categories_sub_roles] FOREIGN KEY([sub_role_id])
REFERENCES [dbo].[NIV_Sub_Roles] ([sub_role_id])
GO

ALTER TABLE [dbo].[NIV_Sub_Role_Categories] CHECK CONSTRAINT [FK_categories_sub_roles]
GO
