-- Defaults / foreign keys / check constraints for [dbo].[Niv_Community_Notices]
ALTER TABLE [dbo].[Niv_Community_Notices]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Notices_Niv_Community_Notice_Categories] FOREIGN KEY([notice_id])
REFERENCES [dbo].[Niv_Community_Notice_Categories] ([notice_cate_id])
GO

ALTER TABLE [dbo].[Niv_Community_Notices] CHECK CONSTRAINT [FK_Niv_Community_Notices_Niv_Community_Notice_Categories]
GO

ALTER TABLE [dbo].[Niv_Community_Notices]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Notices_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Community_Notices] CHECK CONSTRAINT [FK_Niv_Community_Notices_Niv_Society_Registrations]
GO
