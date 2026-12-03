-- Defaults / foreign keys / check constraints for [dbo].[NIV_FCM_Device_Token_Admin]
ALTER TABLE [dbo].[NIV_FCM_Device_Token_Admin]  WITH CHECK ADD  CONSTRAINT [FK_NIV_FCM_Device_Token_Admin_Niv_Admin_Users] FOREIGN KEY([adminid])
REFERENCES [dbo].[Niv_Admin_Users] ([admin_user_id])
GO

ALTER TABLE [dbo].[NIV_FCM_Device_Token_Admin] CHECK CONSTRAINT [FK_NIV_FCM_Device_Token_Admin_Niv_Admin_Users]
GO
