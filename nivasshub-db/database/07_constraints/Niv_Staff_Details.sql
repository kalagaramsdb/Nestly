-- Defaults / foreign keys / check constraints for [dbo].[Niv_Staff_Details]
ALTER TABLE [dbo].[Niv_Staff_Details]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Staff_Details_Niv_Society_Registrations] FOREIGN KEY([soc_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Staff_Details] CHECK CONSTRAINT [FK_Niv_Staff_Details_Niv_Society_Registrations]
GO

ALTER TABLE [dbo].[Niv_Staff_Details]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Staff_Details_Niv_Vendor] FOREIGN KEY([vendor_id])
REFERENCES [dbo].[Niv_Vendor] ([vendor_id])
GO

ALTER TABLE [dbo].[Niv_Staff_Details] CHECK CONSTRAINT [FK_Niv_Staff_Details_Niv_Vendor]
GO
