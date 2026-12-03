-- Defaults / foreign keys / check constraints for [dbo].[NIV_Staff_Registration_Token]
ALTER TABLE [dbo].[NIV_Staff_Registration_Token]  WITH CHECK ADD  CONSTRAINT [FK_NIV_Staff_Registration_Token_Niv_Vendor] FOREIGN KEY([vid])
REFERENCES [dbo].[Niv_Vendor] ([vendor_id])
GO

ALTER TABLE [dbo].[NIV_Staff_Registration_Token] CHECK CONSTRAINT [FK_NIV_Staff_Registration_Token_Niv_Vendor]
GO
