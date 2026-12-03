-- Defaults / foreign keys / check constraints for [dbo].[NIV_Pets]
ALTER TABLE [dbo].[NIV_Pets] ADD  CONSTRAINT [DF_NIV_Pets_vacc_status]  DEFAULT ('N') FOR [vaccination_status]
GO

ALTER TABLE [dbo].[NIV_Pets] ADD  CONSTRAINT [DF_NIV_Pets_active]  DEFAULT ('Y') FOR [is_active]
GO

ALTER TABLE [dbo].[NIV_Pets] ADD  CONSTRAINT [DF_NIV_Pets_created]  DEFAULT (getdate()) FOR [created_on]
GO

ALTER TABLE [dbo].[NIV_Pets]  WITH CHECK ADD  CONSTRAINT [FK_NIV_Pets_Breed] FOREIGN KEY([breed_id])
REFERENCES [dbo].[NIV_Pet_Breeds] ([breed_id])
GO

ALTER TABLE [dbo].[NIV_Pets] CHECK CONSTRAINT [FK_NIV_Pets_Breed]
GO

ALTER TABLE [dbo].[NIV_Pets]  WITH CHECK ADD  CONSTRAINT [FK_NIV_Pets_Type] FOREIGN KEY([pet_type_id])
REFERENCES [dbo].[NIV_Pet_Types] ([pet_type_id])
GO

ALTER TABLE [dbo].[NIV_Pets] CHECK CONSTRAINT [FK_NIV_Pets_Type]
GO
