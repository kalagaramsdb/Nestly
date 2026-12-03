-- Defaults / foreign keys / check constraints for [dbo].[Niv_Vehicle_Brand_Master]
ALTER TABLE [dbo].[Niv_Vehicle_Brand_Master] ADD  DEFAULT ('A') FOR [isactive]
GO

ALTER TABLE [dbo].[Niv_Vehicle_Brand_Master] ADD  DEFAULT (getdate()) FOR [created_on]
GO

ALTER TABLE [dbo].[Niv_Vehicle_Brand_Master]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Vehicle_Brand_Master_Type] FOREIGN KEY([vehicle_type])
REFERENCES [dbo].[Niv_Vehicle_Type_Master] ([vehicle_type])
GO

ALTER TABLE [dbo].[Niv_Vehicle_Brand_Master] CHECK CONSTRAINT [FK_Niv_Vehicle_Brand_Master_Type]
GO
