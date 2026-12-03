-- Defaults / foreign keys / check constraints for [dbo].[NIV_FCM_Device_Tokens]
ALTER TABLE [dbo].[NIV_FCM_Device_Tokens]  WITH CHECK ADD  CONSTRAINT [FK_NIV_FCM_Device_Tokens_Niv_Users] FOREIGN KEY([userid])
REFERENCES [dbo].[Niv_Users] ([id])
GO

ALTER TABLE [dbo].[NIV_FCM_Device_Tokens] CHECK CONSTRAINT [FK_NIV_FCM_Device_Tokens_Niv_Users]
GO
