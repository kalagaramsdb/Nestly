-- Defaults / foreign keys / check constraints for [dbo].[NIV_FCM_Device_Token_Vendor]
ALTER TABLE [dbo].[NIV_FCM_Device_Token_Vendor]  WITH CHECK ADD  CONSTRAINT [FK_NIV_FCM_Device_Token_Vendor_Niv_Vendor] FOREIGN KEY([vendorid])
REFERENCES [dbo].[Niv_Vendor] ([vendor_id])
GO

ALTER TABLE [dbo].[NIV_FCM_Device_Token_Vendor] CHECK CONSTRAINT [FK_NIV_FCM_Device_Token_Vendor_Niv_Vendor]
GO
