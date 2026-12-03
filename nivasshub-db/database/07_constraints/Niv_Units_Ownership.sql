-- Defaults / foreign keys / check constraints for [dbo].[Niv_Units_Ownership]
ALTER TABLE [dbo].[Niv_Units_Ownership]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Units_Ownership_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
GO

ALTER TABLE [dbo].[Niv_Units_Ownership] CHECK CONSTRAINT [FK_Niv_Units_Ownership_Niv_Residents]
GO

ALTER TABLE [dbo].[Niv_Units_Ownership]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Units_Ownership_Niv_Units] FOREIGN KEY([unit_id])
REFERENCES [dbo].[Niv_Units] ([units_id])
GO

ALTER TABLE [dbo].[Niv_Units_Ownership] CHECK CONSTRAINT [FK_Niv_Units_Ownership_Niv_Units]
GO
