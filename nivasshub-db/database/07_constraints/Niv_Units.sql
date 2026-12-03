-- Defaults / foreign keys / check constraints for [dbo].[Niv_Units]
ALTER TABLE [dbo].[Niv_Units]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Units_Niv_Floors] FOREIGN KEY([floor_id])
REFERENCES [dbo].[Niv_Floors] ([floor_id])
GO

ALTER TABLE [dbo].[Niv_Units] CHECK CONSTRAINT [FK_Niv_Units_Niv_Floors]
GO

ALTER TABLE [dbo].[Niv_Units]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Units_Niv_Towers] FOREIGN KEY([tower_id])
REFERENCES [dbo].[Niv_Towers] ([tower_id])
GO

ALTER TABLE [dbo].[Niv_Units] CHECK CONSTRAINT [FK_Niv_Units_Niv_Towers]
GO

ALTER TABLE [dbo].[Niv_Units]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Units_ParentTable] FOREIGN KEY([soc_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Units] CHECK CONSTRAINT [FK_Niv_Units_ParentTable]
GO
