-- Defaults / foreign keys / check constraints for [dbo].[Niv_Intelligence_Chatbot_Conversations]
ALTER TABLE [dbo].[Niv_Intelligence_Chatbot_Conversations]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Intelligence_Chatbot_Conversations_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Intelligence_Chatbot_Conversations] CHECK CONSTRAINT [FK_Niv_Intelligence_Chatbot_Conversations_Niv_Society_Registrations]
GO
