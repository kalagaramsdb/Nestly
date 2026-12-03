-- Defaults / foreign keys / check constraints for [dbo].[Niv_Residents]
ALTER TABLE [dbo].[Niv_Residents]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Residents_Niv_Society_Registrations] FOREIGN KEY([soc_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Residents] CHECK CONSTRAINT [FK_Niv_Residents_Niv_Society_Registrations]
GO

ALTER TABLE [dbo].[Niv_Residents]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Residents_Niv_Units] FOREIGN KEY([unit_id])
REFERENCES [dbo].[Niv_Units] ([units_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Residents] CHECK CONSTRAINT [FK_Niv_Residents_Niv_Units]
GO
