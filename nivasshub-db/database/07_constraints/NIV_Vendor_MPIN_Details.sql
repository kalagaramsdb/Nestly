-- Defaults / foreign keys / check constraints for [dbo].[NIV_Vendor_MPIN_Details]
ALTER TABLE [dbo].[NIV_Vendor_MPIN_Details]  WITH CHECK ADD  CONSTRAINT [FK_NIV_Vendor_MPIN_Details_Niv_Vendor] FOREIGN KEY([vendorid])
REFERENCES [dbo].[Niv_Vendor] ([vendor_id])
GO

ALTER TABLE [dbo].[NIV_Vendor_MPIN_Details] CHECK CONSTRAINT [FK_NIV_Vendor_MPIN_Details_Niv_Vendor]
GO

ALTER TABLE [dbo].[NIV_Vendor_MPIN_Details]  WITH CHECK ADD  CONSTRAINT [FK_NIV_Vendor_MPIN_Details_Niv_Vendor1] FOREIGN KEY([vendorid])
REFERENCES [dbo].[Niv_Vendor] ([vendor_id])
GO

ALTER TABLE [dbo].[NIV_Vendor_MPIN_Details] CHECK CONSTRAINT [FK_NIV_Vendor_MPIN_Details_Niv_Vendor1]
GO

ALTER TABLE [dbo].[NIV_Vendor_MPIN_Details]  WITH CHECK ADD  CONSTRAINT [FK_NIV_Vendor_MPIN_Details_Niv_Vendor2] FOREIGN KEY([vendorid])
REFERENCES [dbo].[Niv_Vendor] ([vendor_id])
GO

ALTER TABLE [dbo].[NIV_Vendor_MPIN_Details] CHECK CONSTRAINT [FK_NIV_Vendor_MPIN_Details_Niv_Vendor2]
GO
