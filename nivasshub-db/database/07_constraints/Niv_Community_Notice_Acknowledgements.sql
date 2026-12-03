-- Defaults / foreign keys / check constraints for [dbo].[Niv_Community_Notice_Acknowledgements]
ALTER TABLE [dbo].[Niv_Community_Notice_Acknowledgements]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Notice_Acknowledgements_Niv_Community_Notices] FOREIGN KEY([notice_id])
REFERENCES [dbo].[Niv_Community_Notices] ([notice_id])
GO

ALTER TABLE [dbo].[Niv_Community_Notice_Acknowledgements] CHECK CONSTRAINT [FK_Niv_Community_Notice_Acknowledgements_Niv_Community_Notices]
GO
