-- Defaults / foreign keys / check constraints for [dbo].[Niv_Shift_Master]
ALTER TABLE [dbo].[Niv_Shift_Master]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Shift_Master_Society] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Shift_Master] CHECK CONSTRAINT [FK_Niv_Shift_Master_Society]
GO
