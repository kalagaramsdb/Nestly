-- Defaults / foreign keys / check constraints for [dbo].[Niv_Floors]
ALTER TABLE [dbo].[Niv_Floors]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Floors_Niv_Towers] FOREIGN KEY([tower_id])
REFERENCES [dbo].[Niv_Towers] ([tower_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Floors] CHECK CONSTRAINT [FK_Niv_Floors_Niv_Towers]
GO
