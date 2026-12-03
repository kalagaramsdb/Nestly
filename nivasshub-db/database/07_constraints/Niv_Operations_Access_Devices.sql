-- Defaults / foreign keys / check constraints for [dbo].[Niv_Operations_Access_Devices]
ALTER TABLE [dbo].[Niv_Operations_Access_Devices]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Access_Devices_Niv_Gate_Details] FOREIGN KEY([gate_id])
REFERENCES [dbo].[Niv_Gate_Details] ([gate_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Access_Devices] CHECK CONSTRAINT [FK_Niv_Operations_Access_Devices_Niv_Gate_Details]
GO

ALTER TABLE [dbo].[Niv_Operations_Access_Devices]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Access_Devices_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Access_Devices] CHECK CONSTRAINT [FK_Niv_Operations_Access_Devices_Niv_Society_Registrations]
GO
