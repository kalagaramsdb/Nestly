-- Defaults / foreign keys / check constraints for [dbo].[Niv_Intelligence_Ai_Model_Predictions]
ALTER TABLE [dbo].[Niv_Intelligence_Ai_Model_Predictions]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Intelligence_Ai_Model_Predictions_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Intelligence_Ai_Model_Predictions] CHECK CONSTRAINT [FK_Niv_Intelligence_Ai_Model_Predictions_Niv_Society_Registrations]
GO
