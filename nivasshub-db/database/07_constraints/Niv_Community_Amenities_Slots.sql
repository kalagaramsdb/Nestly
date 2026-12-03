-- Defaults / foreign keys / check constraints for [dbo].[Niv_Community_Amenities_Slots]
ALTER TABLE [dbo].[Niv_Community_Amenities_Slots]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Amenities_Slots_Niv_Community_Amenities_Details] FOREIGN KEY([amenity_id])
REFERENCES [dbo].[Niv_Community_Amenities_Details] ([aminities_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Community_Amenities_Slots] CHECK CONSTRAINT [FK_Niv_Community_Amenities_Slots_Niv_Community_Amenities_Details]
GO
