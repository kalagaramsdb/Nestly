-- Defaults / foreign keys / check constraints for [dbo].[Niv_Guard_Attendance]
ALTER TABLE [dbo].[Niv_Guard_Attendance]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Guard_Attendance_Niv_Duty_Roaster_Guard] FOREIGN KEY([roaster_id])
REFERENCES [dbo].[Niv_Duty_Roaster_Guard] ([id])
GO

ALTER TABLE [dbo].[Niv_Guard_Attendance] CHECK CONSTRAINT [FK_Niv_Guard_Attendance_Niv_Duty_Roaster_Guard]
GO

ALTER TABLE [dbo].[Niv_Guard_Attendance]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Guard_Attendance_Niv_Staff_Details] FOREIGN KEY([staff_id])
REFERENCES [dbo].[Niv_Staff_Details] ([staff_id])
GO

ALTER TABLE [dbo].[Niv_Guard_Attendance] CHECK CONSTRAINT [FK_Niv_Guard_Attendance_Niv_Staff_Details]
GO
