-- Defaults / foreign keys / check constraints for [dbo].[NIV_Pet_Breeds]
ALTER TABLE [dbo].[NIV_Pet_Breeds] ADD  DEFAULT ('A') FOR [is_active]
GO

ALTER TABLE [dbo].[NIV_Pet_Breeds] ADD  DEFAULT (getdate()) FOR [created_on]
GO

ALTER TABLE [dbo].[NIV_Pet_Breeds]  WITH CHECK ADD  CONSTRAINT [FK_NIV_Pet_Breeds_Pet_Types] FOREIGN KEY([pet_type_id])
REFERENCES [dbo].[NIV_Pet_Types] ([pet_type_id])
GO

ALTER TABLE [dbo].[NIV_Pet_Breeds] CHECK CONSTRAINT [FK_NIV_Pet_Breeds_Pet_Types]
GO
