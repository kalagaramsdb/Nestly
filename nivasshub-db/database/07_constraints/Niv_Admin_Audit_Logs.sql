-- Defaults / foreign keys / check constraints for [dbo].[Niv_Admin_Audit_Logs]
ALTER TABLE [dbo].[Niv_Admin_Audit_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Admin_Audit_Logs_Niv_Admin_Users] FOREIGN KEY([admin_user_id])
REFERENCES [dbo].[Niv_Admin_Users] ([admin_user_id])
GO

ALTER TABLE [dbo].[Niv_Admin_Audit_Logs] CHECK CONSTRAINT [FK_Niv_Admin_Audit_Logs_Niv_Admin_Users]
GO

ALTER TABLE [dbo].[Niv_Admin_Audit_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Admin_Audit_Logs_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Admin_Audit_Logs] CHECK CONSTRAINT [FK_Niv_Admin_Audit_Logs_Niv_Society_Registrations]
GO
