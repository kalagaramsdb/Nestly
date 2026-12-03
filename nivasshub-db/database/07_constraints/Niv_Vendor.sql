-- Defaults / foreign keys / check constraints for [dbo].[Niv_Vendor]
ALTER TABLE [dbo].[Niv_Vendor]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Vendor_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Vendor] CHECK CONSTRAINT [FK_Niv_Vendor_Niv_Society_Registrations]
GO
