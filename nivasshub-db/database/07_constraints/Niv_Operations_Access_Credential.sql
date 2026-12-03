-- Defaults / foreign keys / check constraints for [dbo].[Niv_Operations_Access_Credential]
ALTER TABLE [dbo].[Niv_Operations_Access_Credential]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Access_Credential_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Operations_Access_Credential] CHECK CONSTRAINT [FK_Niv_Operations_Access_Credential_Niv_Residents]
GO

ALTER TABLE [dbo].[Niv_Operations_Access_Credential]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Access_Credential_Niv_Staff_Details] FOREIGN KEY([staff_id])
REFERENCES [dbo].[Niv_Staff_Details] ([staff_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Operations_Access_Credential] CHECK CONSTRAINT [FK_Niv_Operations_Access_Credential_Niv_Staff_Details]
GO
