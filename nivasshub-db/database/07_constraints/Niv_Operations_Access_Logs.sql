-- Defaults / foreign keys / check constraints for [dbo].[Niv_Operations_Access_Logs]
ALTER TABLE [dbo].[Niv_Operations_Access_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Access_Logs] FOREIGN KEY([device_id])
REFERENCES [dbo].[Niv_Operations_Access_Devices] ([access_devices_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Access_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Access_Logs]
GO

ALTER TABLE [dbo].[Niv_Operations_Access_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Access_Logs_Niv_Operations_Access_Credential] FOREIGN KEY([credential_id])
REFERENCES [dbo].[Niv_Operations_Access_Credential] ([access_credential_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Access_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Access_Logs_Niv_Operations_Access_Credential]
GO

ALTER TABLE [dbo].[Niv_Operations_Access_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Access_Logs_Niv_Operations_Access_Logs] FOREIGN KEY([access_logs_id])
REFERENCES [dbo].[Niv_Operations_Access_Logs] ([access_logs_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Access_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Access_Logs_Niv_Operations_Access_Logs]
GO

ALTER TABLE [dbo].[Niv_Operations_Access_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Access_Logs_Niv_Operations_Visitor_Entry_Logs] FOREIGN KEY([visitor_entry_log_id])
REFERENCES [dbo].[Niv_Operations_Visitor_Entry_Logs] ([visitor_entry_logs_id])
ON DELETE SET NULL
GO

ALTER TABLE [dbo].[Niv_Operations_Access_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Access_Logs_Niv_Operations_Visitor_Entry_Logs]
GO
