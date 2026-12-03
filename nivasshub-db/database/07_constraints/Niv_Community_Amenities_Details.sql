-- Defaults / foreign keys / check constraints for [dbo].[Niv_Community_Amenities_Details]
ALTER TABLE [dbo].[Niv_Community_Amenities_Details]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Amenities_Details_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Community_Amenities_Details] CHECK CONSTRAINT [FK_Niv_Community_Amenities_Details_Niv_Society_Registrations]
GO
