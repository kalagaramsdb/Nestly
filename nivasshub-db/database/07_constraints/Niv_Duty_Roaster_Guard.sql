-- Defaults / foreign keys / check constraints for [dbo].[Niv_Duty_Roaster_Guard]
ALTER TABLE [dbo].[Niv_Duty_Roaster_Guard]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Duty_Roaster_Guard_Niv_Gate_Details] FOREIGN KEY([gate_id])
REFERENCES [dbo].[Niv_Gate_Details] ([gate_id])
GO

ALTER TABLE [dbo].[Niv_Duty_Roaster_Guard] CHECK CONSTRAINT [FK_Niv_Duty_Roaster_Guard_Niv_Gate_Details]
GO

ALTER TABLE [dbo].[Niv_Duty_Roaster_Guard]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Duty_Roaster_Guard_Niv_Society_Registrations] FOREIGN KEY([soc_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Duty_Roaster_Guard] CHECK CONSTRAINT [FK_Niv_Duty_Roaster_Guard_Niv_Society_Registrations]
GO

ALTER TABLE [dbo].[Niv_Duty_Roaster_Guard]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Duty_Roaster_Guard_Niv_Staff_Details] FOREIGN KEY([staff_id])
REFERENCES [dbo].[Niv_Staff_Details] ([staff_id])
GO

ALTER TABLE [dbo].[Niv_Duty_Roaster_Guard] CHECK CONSTRAINT [FK_Niv_Duty_Roaster_Guard_Niv_Staff_Details]
GO

ALTER TABLE [dbo].[Niv_Duty_Roaster_Guard]  WITH CHECK ADD  CONSTRAINT [FK_Roaster_Shifts] FOREIGN KEY([shift_id])
REFERENCES [dbo].[Niv_Shift_Master] ([shift_id])
GO

ALTER TABLE [dbo].[Niv_Duty_Roaster_Guard] CHECK CONSTRAINT [FK_Roaster_Shifts]
GO
