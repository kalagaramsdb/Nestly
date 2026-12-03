-- Defaults / foreign keys / check constraints for [dbo].[NIV_Sub_Roles]
ALTER TABLE [dbo].[NIV_Sub_Roles]  WITH CHECK ADD  CONSTRAINT [FK_sub_roles_roles] FOREIGN KEY([role_id])
REFERENCES [dbo].[Niv_Roles] ([role_id])
GO

ALTER TABLE [dbo].[NIV_Sub_Roles] CHECK CONSTRAINT [FK_sub_roles_roles]
GO
