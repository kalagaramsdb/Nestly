-- Defaults / foreign keys / check constraints for [dbo].[NIV_Domestic_Staff_Role]
ALTER TABLE [dbo].[NIV_Domestic_Staff_Role] ADD  DEFAULT ((0)) FOR [display_order]
GO

ALTER TABLE [dbo].[NIV_Domestic_Staff_Role] ADD  DEFAULT ('A') FOR [is_active]
GO

ALTER TABLE [dbo].[NIV_Domestic_Staff_Role] ADD  DEFAULT (getdate()) FOR [created_at]
GO

ALTER TABLE [dbo].[NIV_Domestic_Staff_Role] ADD  DEFAULT (getdate()) FOR [updated_on]
GO

ALTER TABLE [dbo].[NIV_Domestic_Staff_Role]  WITH CHECK ADD  CONSTRAINT [FK_domestic_staff_role_admin] FOREIGN KEY([created_by])
REFERENCES [dbo].[Niv_Admin_Users] ([admin_user_id])
GO

ALTER TABLE [dbo].[NIV_Domestic_Staff_Role] CHECK CONSTRAINT [FK_domestic_staff_role_admin]
GO

ALTER TABLE [dbo].[NIV_Domestic_Staff_Role]  WITH CHECK ADD  CONSTRAINT [CK_domestic_staff_role_is_active] CHECK  (([is_active]='N' OR [is_active]='A'))
GO

ALTER TABLE [dbo].[NIV_Domestic_Staff_Role] CHECK CONSTRAINT [CK_domestic_staff_role_is_active]
GO
