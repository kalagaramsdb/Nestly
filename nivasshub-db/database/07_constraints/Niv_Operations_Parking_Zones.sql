-- Defaults / foreign keys / check constraints for [dbo].[Niv_Operations_Parking_Zones]
ALTER TABLE [dbo].[Niv_Operations_Parking_Zones]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Parking_Zones_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Operations_Parking_Zones] CHECK CONSTRAINT [FK_Niv_Operations_Parking_Zones_Niv_Society_Registrations]
GO

ALTER TABLE [dbo].[Niv_Operations_Parking_Zones]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Parking_Zones_Niv_Towers] FOREIGN KEY([tower_id])
REFERENCES [dbo].[Niv_Towers] ([tower_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Parking_Zones] CHECK CONSTRAINT [FK_Niv_Operations_Parking_Zones_Niv_Towers]
GO
