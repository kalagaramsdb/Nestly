-- Defaults / foreign keys / check constraints for [dbo].[Niv_Operations_Parking_Slots]
ALTER TABLE [dbo].[Niv_Operations_Parking_Slots]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Parking_Slots_Niv_Operations_Parking_Zones] FOREIGN KEY([zone_id])
REFERENCES [dbo].[Niv_Operations_Parking_Zones] ([parking_zone])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Operations_Parking_Slots] CHECK CONSTRAINT [FK_Niv_Operations_Parking_Slots_Niv_Operations_Parking_Zones]
GO
