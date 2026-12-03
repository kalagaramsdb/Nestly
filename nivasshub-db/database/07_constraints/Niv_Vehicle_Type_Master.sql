-- Defaults / foreign keys / check constraints for [dbo].[Niv_Vehicle_Type_Master]
ALTER TABLE [dbo].[Niv_Vehicle_Type_Master] ADD  CONSTRAINT [DF_Niv_Vehicle_Type_Master_isactive]  DEFAULT ('A') FOR [isactive]
GO

ALTER TABLE [dbo].[Niv_Vehicle_Type_Master]  WITH CHECK ADD  CONSTRAINT [CK_Niv_Vehicle_Type_Master_isactive] CHECK  (([isactive]='I' OR [isactive]='A'))
GO

ALTER TABLE [dbo].[Niv_Vehicle_Type_Master] CHECK CONSTRAINT [CK_Niv_Vehicle_Type_Master_isactive]
GO
