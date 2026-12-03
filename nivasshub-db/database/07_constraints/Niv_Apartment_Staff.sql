-- Defaults / foreign keys / check constraints for [dbo].[Niv_Apartment_Staff]
ALTER TABLE [dbo].[Niv_Apartment_Staff]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Apartment_Staff_Niv_Staff_Details] FOREIGN KEY([staff_id])
REFERENCES [dbo].[Niv_Staff_Details] ([staff_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Apartment_Staff] CHECK CONSTRAINT [FK_Niv_Apartment_Staff_Niv_Staff_Details]
GO

ALTER TABLE [dbo].[Niv_Apartment_Staff]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Apartment_Staff_Niv_Units] FOREIGN KEY([apartment_id])
REFERENCES [dbo].[Niv_Units] ([units_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Apartment_Staff] CHECK CONSTRAINT [FK_Niv_Apartment_Staff_Niv_Units]
GO
