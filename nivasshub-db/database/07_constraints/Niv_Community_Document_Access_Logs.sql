-- Defaults / foreign keys / check constraints for [dbo].[Niv_Community_Document_Access_Logs]
ALTER TABLE [dbo].[Niv_Community_Document_Access_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Document_Access_Logs_Niv_Community_Documents] FOREIGN KEY([document_id])
REFERENCES [dbo].[Niv_Community_Documents] ([document_id])
GO

ALTER TABLE [dbo].[Niv_Community_Document_Access_Logs] CHECK CONSTRAINT [FK_Niv_Community_Document_Access_Logs_Niv_Community_Documents]
GO

ALTER TABLE [dbo].[Niv_Community_Document_Access_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Document_Access_Logs_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
GO

ALTER TABLE [dbo].[Niv_Community_Document_Access_Logs] CHECK CONSTRAINT [FK_Niv_Community_Document_Access_Logs_Niv_Residents]
GO
