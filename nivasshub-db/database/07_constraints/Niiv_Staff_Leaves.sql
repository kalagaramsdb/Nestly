-- Defaults / foreign keys / check constraints for [dbo].[Niiv_Staff_Leaves]
ALTER TABLE [dbo].[Niiv_Staff_Leaves]  WITH CHECK ADD  CONSTRAINT [FK_Niiv_Staff_Leaves_Niv_Staff_Details] FOREIGN KEY([staff_id])
REFERENCES [dbo].[Niv_Staff_Details] ([staff_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niiv_Staff_Leaves] CHECK CONSTRAINT [FK_Niiv_Staff_Leaves_Niv_Staff_Details]
GO
