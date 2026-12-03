-- Defaults / foreign keys / check constraints for [dbo].[Niv_User_Roles]
ALTER TABLE [dbo].[Niv_User_Roles]  WITH CHECK ADD  CONSTRAINT [FK_Niv_User_Roles_Niv_Roles] FOREIGN KEY([role_id])
REFERENCES [dbo].[Niv_Roles] ([role_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_User_Roles] CHECK CONSTRAINT [FK_Niv_User_Roles_Niv_Roles]
GO

ALTER TABLE [dbo].[Niv_User_Roles]  WITH CHECK ADD  CONSTRAINT [FK_Niv_User_Roles_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_User_Roles] CHECK CONSTRAINT [FK_Niv_User_Roles_Niv_Society_Registrations]
GO

ALTER TABLE [dbo].[Niv_User_Roles]  WITH CHECK ADD  CONSTRAINT [FK_Niv_User_Roles_Niv_Users] FOREIGN KEY([user_id])
REFERENCES [dbo].[Niv_Users] ([id])
GO

ALTER TABLE [dbo].[Niv_User_Roles] CHECK CONSTRAINT [FK_Niv_User_Roles_Niv_Users]
GO
