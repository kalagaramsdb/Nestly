-- Defaults / foreign keys / check constraints for [dbo].[Niv_Admin_Users]
ALTER TABLE [dbo].[Niv_Admin_Users]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Admin_Users_Niv_Roles] FOREIGN KEY([role_id])
REFERENCES [dbo].[Niv_Roles] ([role_id])
GO

ALTER TABLE [dbo].[Niv_Admin_Users] CHECK CONSTRAINT [FK_Niv_Admin_Users_Niv_Roles]
GO

ALTER TABLE [dbo].[Niv_Admin_Users]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Admin_Users_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Admin_Users] CHECK CONSTRAINT [FK_Niv_Admin_Users_Niv_Society_Registrations]
GO

ALTER TABLE [dbo].[Niv_Admin_Users]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Admin_Users_Niv_Users] FOREIGN KEY([user_id])
REFERENCES [dbo].[Niv_Users] ([id])
GO

ALTER TABLE [dbo].[Niv_Admin_Users] CHECK CONSTRAINT [FK_Niv_Admin_Users_Niv_Users]
GO
