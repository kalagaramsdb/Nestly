-- Defaults / foreign keys / check constraints for [dbo].[Niv_Operations_Visitor_Parking_Logs]
ALTER TABLE [dbo].[Niv_Operations_Visitor_Parking_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Visitor_Parking_Logs_Niv_Operations_Parking_Slots] FOREIGN KEY([parking_slot_id])
REFERENCES [dbo].[Niv_Operations_Parking_Slots] ([parking_slot_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Parking_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Visitor_Parking_Logs_Niv_Operations_Parking_Slots]
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Parking_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Visitor_Parking_Logs_Niv_Operations_Visitor_Entry_Logs] FOREIGN KEY([visitor_entry_log_id])
REFERENCES [dbo].[Niv_Operations_Visitor_Entry_Logs] ([visitor_entry_logs_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Parking_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Visitor_Parking_Logs_Niv_Operations_Visitor_Entry_Logs]
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Parking_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Visitor_Parking_Logs_Niv_Operations_Visitor_Entry_Logs1] FOREIGN KEY([visitor_entry_log_id])
REFERENCES [dbo].[Niv_Operations_Visitor_Entry_Logs] ([visitor_entry_logs_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Parking_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Visitor_Parking_Logs_Niv_Operations_Visitor_Entry_Logs1]
GO
