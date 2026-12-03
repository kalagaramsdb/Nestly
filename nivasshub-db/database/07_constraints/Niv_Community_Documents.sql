-- Defaults / foreign keys / check constraints for [dbo].[Niv_Community_Documents]
ALTER TABLE [dbo].[Niv_Community_Documents]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Documents_Niv_Community_Document_Categories] FOREIGN KEY([category_id])
REFERENCES [dbo].[Niv_Community_Document_Categories] ([document_categories_id])
GO

ALTER TABLE [dbo].[Niv_Community_Documents] CHECK CONSTRAINT [FK_Niv_Community_Documents_Niv_Community_Document_Categories]
GO

ALTER TABLE [dbo].[Niv_Community_Documents]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Documents_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Community_Documents] CHECK CONSTRAINT [FK_Niv_Community_Documents_Niv_Society_Registrations]
GO
