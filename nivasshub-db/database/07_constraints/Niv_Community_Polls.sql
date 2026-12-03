-- Defaults / foreign keys / check constraints for [dbo].[Niv_Community_Polls]
ALTER TABLE [dbo].[Niv_Community_Polls]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Polls_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Community_Polls] CHECK CONSTRAINT [FK_Niv_Community_Polls_Niv_Society_Registrations]
GO
