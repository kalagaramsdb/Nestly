-- Defaults / foreign keys / check constraints for [dbo].[NIV_Food_Delivery_Companies_List]
ALTER TABLE [dbo].[NIV_Food_Delivery_Companies_List]  WITH CHECK ADD  CONSTRAINT [FK_NIV_Food_Delivery_Companies_List_Niv_Admin_Users] FOREIGN KEY([updated_by])
REFERENCES [dbo].[Niv_Admin_Users] ([admin_user_id])
GO

ALTER TABLE [dbo].[NIV_Food_Delivery_Companies_List] CHECK CONSTRAINT [FK_NIV_Food_Delivery_Companies_List_Niv_Admin_Users]
GO
