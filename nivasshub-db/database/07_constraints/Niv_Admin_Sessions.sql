-- Defaults / foreign keys / check constraints for [dbo].[Niv_Admin_Sessions]
ALTER TABLE [dbo].[Niv_Admin_Sessions]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Admin_Sessions_Niv_Admin_Users] FOREIGN KEY([admin_user_id])
REFERENCES [dbo].[Niv_Admin_Users] ([admin_user_id])
GO

ALTER TABLE [dbo].[Niv_Admin_Sessions] CHECK CONSTRAINT [FK_Niv_Admin_Sessions_Niv_Admin_Users]
GO
