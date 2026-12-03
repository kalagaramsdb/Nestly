-- Defaults / foreign keys / check constraints for [dbo].[NIV_Vendor_Sessions]
ALTER TABLE [dbo].[NIV_Vendor_Sessions]  WITH CHECK ADD  CONSTRAINT [FK_NIV_Vendor_Sessions_Niv_Society_Registrations] FOREIGN KEY([soc_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[NIV_Vendor_Sessions] CHECK CONSTRAINT [FK_NIV_Vendor_Sessions_Niv_Society_Registrations]
GO

ALTER TABLE [dbo].[NIV_Vendor_Sessions]  WITH CHECK ADD  CONSTRAINT [FK_NIV_Vendor_Sessions_Niv_Vendor] FOREIGN KEY([Vendorid])
REFERENCES [dbo].[Niv_Vendor] ([vendor_id])
GO

ALTER TABLE [dbo].[NIV_Vendor_Sessions] CHECK CONSTRAINT [FK_NIV_Vendor_Sessions_Niv_Vendor]
GO
