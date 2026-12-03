-- Defaults / foreign keys / check constraints for [dbo].[Niv_Feature_Flags]
ALTER TABLE [dbo].[Niv_Feature_Flags]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Feature_Flags_Niv_Admin_Users] FOREIGN KEY([overridden_by])
REFERENCES [dbo].[Niv_Admin_Users] ([admin_user_id])
GO

ALTER TABLE [dbo].[Niv_Feature_Flags] CHECK CONSTRAINT [FK_Niv_Feature_Flags_Niv_Admin_Users]
GO

ALTER TABLE [dbo].[Niv_Feature_Flags]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Feature_Flags_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Feature_Flags] CHECK CONSTRAINT [FK_Niv_Feature_Flags_Niv_Society_Registrations]
GO
