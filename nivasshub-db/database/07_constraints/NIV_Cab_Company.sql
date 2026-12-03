-- Defaults / foreign keys / check constraints for [dbo].[NIV_Cab_Company]
ALTER TABLE [dbo].[NIV_Cab_Company]  WITH CHECK ADD  CONSTRAINT [FK_NIV_Cab_Company_Niv_Admin_Users] FOREIGN KEY([updated_by])
REFERENCES [dbo].[Niv_Admin_Users] ([admin_user_id])
GO

ALTER TABLE [dbo].[NIV_Cab_Company] CHECK CONSTRAINT [FK_NIV_Cab_Company_Niv_Admin_Users]
GO
