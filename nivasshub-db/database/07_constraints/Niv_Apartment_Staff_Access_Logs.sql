-- Defaults / foreign keys / check constraints for [dbo].[Niv_Apartment_Staff_Access_Logs]
ALTER TABLE [dbo].[Niv_Apartment_Staff_Access_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Apartment_Staff_Access_Logs_Niv_Apartment_Staff] FOREIGN KEY([apartment_staff_id])
REFERENCES [dbo].[Niv_Apartment_Staff] ([apartment_staff_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Apartment_Staff_Access_Logs] CHECK CONSTRAINT [FK_Niv_Apartment_Staff_Access_Logs_Niv_Apartment_Staff]
GO

ALTER TABLE [dbo].[Niv_Apartment_Staff_Access_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Apartment_Staff_Access_Logs_Niv_Gate_Details] FOREIGN KEY([gate_id])
REFERENCES [dbo].[Niv_Gate_Details] ([gate_id])
ON DELETE SET NULL
GO

ALTER TABLE [dbo].[Niv_Apartment_Staff_Access_Logs] CHECK CONSTRAINT [FK_Niv_Apartment_Staff_Access_Logs_Niv_Gate_Details]
GO
