-- Defaults / foreign keys / check constraints for [dbo].[Niv_Community_Poll_Result_Summary]
ALTER TABLE [dbo].[Niv_Community_Poll_Result_Summary]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Poll_Result_Summary_Niv_Community_Poll_Options] FOREIGN KEY([option_id])
REFERENCES [dbo].[Niv_Community_Poll_Options] ([poll_option_id])
GO

ALTER TABLE [dbo].[Niv_Community_Poll_Result_Summary] CHECK CONSTRAINT [FK_Niv_Community_Poll_Result_Summary_Niv_Community_Poll_Options]
GO

ALTER TABLE [dbo].[Niv_Community_Poll_Result_Summary]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Poll_Result_Summary_Niv_Community_Polls] FOREIGN KEY([poll_id])
REFERENCES [dbo].[Niv_Community_Polls] ([poll_id])
GO

ALTER TABLE [dbo].[Niv_Community_Poll_Result_Summary] CHECK CONSTRAINT [FK_Niv_Community_Poll_Result_Summary_Niv_Community_Polls]
GO
