-- Defaults / foreign keys / check constraints for [dbo].[Niv_Operations_Package_Notification]
ALTER TABLE [dbo].[Niv_Operations_Package_Notification]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Package_Notification_Niv_Operations_Package_Logs] FOREIGN KEY([package_notify_id])
REFERENCES [dbo].[Niv_Operations_Package_Logs] ([package_logs_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Operations_Package_Notification] CHECK CONSTRAINT [FK_Niv_Operations_Package_Notification_Niv_Operations_Package_Logs]
GO

ALTER TABLE [dbo].[Niv_Operations_Package_Notification]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Package_Notification_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Operations_Package_Notification] CHECK CONSTRAINT [FK_Niv_Operations_Package_Notification_Niv_Residents]
GO
