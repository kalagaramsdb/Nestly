-- Defaults / foreign keys / check constraints for [dbo].[Niv_Community_Poll_Options]
ALTER TABLE [dbo].[Niv_Community_Poll_Options]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Poll_Options_Niv_Community_Polls] FOREIGN KEY([poll_option_id])
REFERENCES [dbo].[Niv_Community_Polls] ([poll_id])
GO

ALTER TABLE [dbo].[Niv_Community_Poll_Options] CHECK CONSTRAINT [FK_Niv_Community_Poll_Options_Niv_Community_Polls]
GO

ALTER TABLE [dbo].[Niv_Community_Poll_Options]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Poll_Options_Niv_Residents] FOREIGN KEY([candidate_resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
GO

ALTER TABLE [dbo].[Niv_Community_Poll_Options] CHECK CONSTRAINT [FK_Niv_Community_Poll_Options_Niv_Residents]
GO
