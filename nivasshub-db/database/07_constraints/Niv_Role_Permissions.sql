-- Defaults / foreign keys / check constraints for [dbo].[Niv_Role_Permissions]
ALTER TABLE [dbo].[Niv_Role_Permissions]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Role_Permissions_Niv_Permissions] FOREIGN KEY([permission_id])
REFERENCES [dbo].[Niv_Permissions] ([permission_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Role_Permissions] CHECK CONSTRAINT [FK_Niv_Role_Permissions_Niv_Permissions]
GO

ALTER TABLE [dbo].[Niv_Role_Permissions]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Role_Permissions_Niv_Roles] FOREIGN KEY([role_id])
REFERENCES [dbo].[Niv_Roles] ([role_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Role_Permissions] CHECK CONSTRAINT [FK_Niv_Role_Permissions_Niv_Roles]
GO
