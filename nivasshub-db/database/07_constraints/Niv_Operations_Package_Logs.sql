-- Defaults / foreign keys / check constraints for [dbo].[Niv_Operations_Package_Logs]
ALTER TABLE [dbo].[Niv_Operations_Package_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Package_Logs_Niv_Gate_Details] FOREIGN KEY([gate_id])
REFERENCES [dbo].[Niv_Gate_Details] ([gate_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Package_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Package_Logs_Niv_Gate_Details]
GO

ALTER TABLE [dbo].[Niv_Operations_Package_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Package_Logs_Niv_Operations_Courier_Compaine] FOREIGN KEY([courier_companu_id])
REFERENCES [dbo].[Niv_Operations_Courier_Compaine] ([id])
GO

ALTER TABLE [dbo].[Niv_Operations_Package_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Package_Logs_Niv_Operations_Courier_Compaine]
GO

ALTER TABLE [dbo].[Niv_Operations_Package_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Package_Logs_Niv_Operations_Smart_Locker] FOREIGN KEY([locker_id])
REFERENCES [dbo].[Niv_Operations_Smart_Locker] ([locker_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Package_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Package_Logs_Niv_Operations_Smart_Locker]
GO

ALTER TABLE [dbo].[Niv_Operations_Package_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Package_Logs_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Package_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Package_Logs_Niv_Residents]
GO

ALTER TABLE [dbo].[Niv_Operations_Package_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Package_Logs_Niv_Society_Registrations] FOREIGN KEY([soc_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Package_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Package_Logs_Niv_Society_Registrations]
GO

ALTER TABLE [dbo].[Niv_Operations_Package_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Package_Logs_Niv_Staff_Details] FOREIGN KEY([received_by_staff_id])
REFERENCES [dbo].[Niv_Staff_Details] ([staff_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Package_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Package_Logs_Niv_Staff_Details]
GO

ALTER TABLE [dbo].[Niv_Operations_Package_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Package_Logs_Niv_Units] FOREIGN KEY([unit_id])
REFERENCES [dbo].[Niv_Units] ([units_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Package_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Package_Logs_Niv_Units]
GO
