-- Defaults / foreign keys / check constraints for [dbo].[Niv_Operations_Parking_Allocations]
ALTER TABLE [dbo].[Niv_Operations_Parking_Allocations]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Parking_Allocations_Niv_Operations_Parking_Slots] FOREIGN KEY([slot_id])
REFERENCES [dbo].[Niv_Operations_Parking_Slots] ([parking_slot_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Parking_Allocations] CHECK CONSTRAINT [FK_Niv_Operations_Parking_Allocations_Niv_Operations_Parking_Slots]
GO

ALTER TABLE [dbo].[Niv_Operations_Parking_Allocations]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Parking_Allocations_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Parking_Allocations] CHECK CONSTRAINT [FK_Niv_Operations_Parking_Allocations_Niv_Residents]
GO

ALTER TABLE [dbo].[Niv_Operations_Parking_Allocations]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Parking_Allocations_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Operations_Parking_Allocations] CHECK CONSTRAINT [FK_Niv_Operations_Parking_Allocations_Niv_Society_Registrations]
GO

ALTER TABLE [dbo].[Niv_Operations_Parking_Allocations]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Parking_Allocations_Niv_Units] FOREIGN KEY([unit_id])
REFERENCES [dbo].[Niv_Units] ([units_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Parking_Allocations] CHECK CONSTRAINT [FK_Niv_Operations_Parking_Allocations_Niv_Units]
GO

ALTER TABLE [dbo].[Niv_Operations_Parking_Allocations]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Parking_Allocations_Niv_Vehicles] FOREIGN KEY([vehicle_id])
REFERENCES [dbo].[Niv_Vehicles] ([vehicle_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Parking_Allocations] CHECK CONSTRAINT [FK_Niv_Operations_Parking_Allocations_Niv_Vehicles]
GO
