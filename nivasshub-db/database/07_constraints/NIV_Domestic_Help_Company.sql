-- Defaults / foreign keys / check constraints for [dbo].[NIV_Domestic_Help_Company]
ALTER TABLE [dbo].[NIV_Domestic_Help_Company]  WITH CHECK ADD  CONSTRAINT [FK_NIV_Domestic_Help_Company_Niv_Admin_Users] FOREIGN KEY([updated_by])
REFERENCES [dbo].[Niv_Admin_Users] ([admin_user_id])
GO

ALTER TABLE [dbo].[NIV_Domestic_Help_Company] CHECK CONSTRAINT [FK_NIV_Domestic_Help_Company_Niv_Admin_Users]
GO
