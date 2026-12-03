-- Defaults / foreign keys / check constraints for [dbo].[Niv_Vehicles]
ALTER TABLE [dbo].[Niv_Vehicles]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Vehicles_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
GO

ALTER TABLE [dbo].[Niv_Vehicles] CHECK CONSTRAINT [FK_Niv_Vehicles_Niv_Residents]
GO
