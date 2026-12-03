-- Defaults / foreign keys / check constraints for [dbo].[Niv_Finance_Advance_Payments]
ALTER TABLE [dbo].[Niv_Finance_Advance_Payments]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Advance_Payments_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Advance_Payments] CHECK CONSTRAINT [FK_Niv_Finance_Advance_Payments_Niv_Residents]
GO

ALTER TABLE [dbo].[Niv_Finance_Advance_Payments]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Advance_Payments_Niv_Units] FOREIGN KEY([unit_id])
REFERENCES [dbo].[Niv_Units] ([units_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Advance_Payments] CHECK CONSTRAINT [FK_Niv_Finance_Advance_Payments_Niv_Units]
GO
