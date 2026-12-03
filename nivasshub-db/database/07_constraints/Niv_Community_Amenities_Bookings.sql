-- Defaults / foreign keys / check constraints for [dbo].[Niv_Community_Amenities_Bookings]
ALTER TABLE [dbo].[Niv_Community_Amenities_Bookings]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Amenities_Bookings_Niv_Community_Amenities_Details] FOREIGN KEY([amenity_id])
REFERENCES [dbo].[Niv_Community_Amenities_Details] ([aminities_id])
GO

ALTER TABLE [dbo].[Niv_Community_Amenities_Bookings] CHECK CONSTRAINT [FK_Niv_Community_Amenities_Bookings_Niv_Community_Amenities_Details]
GO

ALTER TABLE [dbo].[Niv_Community_Amenities_Bookings]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Amenities_Bookings_Niv_Community_Amenities_Slots] FOREIGN KEY([slot_id])
REFERENCES [dbo].[Niv_Community_Amenities_Slots] ([slot_id])
GO

ALTER TABLE [dbo].[Niv_Community_Amenities_Bookings] CHECK CONSTRAINT [FK_Niv_Community_Amenities_Bookings_Niv_Community_Amenities_Slots]
GO

ALTER TABLE [dbo].[Niv_Community_Amenities_Bookings]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Amenities_Bookings_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
GO

ALTER TABLE [dbo].[Niv_Community_Amenities_Bookings] CHECK CONSTRAINT [FK_Niv_Community_Amenities_Bookings_Niv_Residents]
GO

ALTER TABLE [dbo].[Niv_Community_Amenities_Bookings]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Amenities_Bookings_Niv_Units] FOREIGN KEY([unit_id])
REFERENCES [dbo].[Niv_Units] ([units_id])
GO

ALTER TABLE [dbo].[Niv_Community_Amenities_Bookings] CHECK CONSTRAINT [FK_Niv_Community_Amenities_Bookings_Niv_Units]
GO
