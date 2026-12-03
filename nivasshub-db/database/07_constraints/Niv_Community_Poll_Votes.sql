-- Defaults / foreign keys / check constraints for [dbo].[Niv_Community_Poll_Votes]
ALTER TABLE [dbo].[Niv_Community_Poll_Votes]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Poll_Votes_Niv_Community_Poll_Options] FOREIGN KEY([option_id])
REFERENCES [dbo].[Niv_Community_Poll_Options] ([poll_option_id])
GO

ALTER TABLE [dbo].[Niv_Community_Poll_Votes] CHECK CONSTRAINT [FK_Niv_Community_Poll_Votes_Niv_Community_Poll_Options]
GO

ALTER TABLE [dbo].[Niv_Community_Poll_Votes]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Poll_Votes_Niv_Community_Polls] FOREIGN KEY([poll_id])
REFERENCES [dbo].[Niv_Community_Polls] ([poll_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Community_Poll_Votes] CHECK CONSTRAINT [FK_Niv_Community_Poll_Votes_Niv_Community_Polls]
GO

ALTER TABLE [dbo].[Niv_Community_Poll_Votes]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Poll_Votes_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
GO

ALTER TABLE [dbo].[Niv_Community_Poll_Votes] CHECK CONSTRAINT [FK_Niv_Community_Poll_Votes_Niv_Residents]
GO

ALTER TABLE [dbo].[Niv_Community_Poll_Votes]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Poll_Votes_Niv_Units] FOREIGN KEY([unit_id])
REFERENCES [dbo].[Niv_Units] ([units_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Community_Poll_Votes] CHECK CONSTRAINT [FK_Niv_Community_Poll_Votes_Niv_Units]
GO
