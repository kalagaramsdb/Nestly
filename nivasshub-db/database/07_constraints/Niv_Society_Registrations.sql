-- Defaults / foreign keys / check constraints for [dbo].[Niv_Society_Registrations]
ALTER TABLE [dbo].[Niv_Society_Registrations]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Society_Registrations_AdminUser] FOREIGN KEY([registeredby_id])
REFERENCES [dbo].[Niv_Admin_Users] ([admin_user_id])
GO

ALTER TABLE [dbo].[Niv_Society_Registrations] CHECK CONSTRAINT [FK_Niv_Society_Registrations_AdminUser]
GO
