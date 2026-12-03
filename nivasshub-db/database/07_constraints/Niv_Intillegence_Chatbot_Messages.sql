-- Defaults / foreign keys / check constraints for [dbo].[Niv_Intillegence_Chatbot_Messages]
ALTER TABLE [dbo].[Niv_Intillegence_Chatbot_Messages]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Intillegence_Chatbot_Messages_Niv_Intelligence_Chatbot_Conversations] FOREIGN KEY([conversation_id])
REFERENCES [dbo].[Niv_Intelligence_Chatbot_Conversations] ([chatbot_conversation_id])
GO

ALTER TABLE [dbo].[Niv_Intillegence_Chatbot_Messages] CHECK CONSTRAINT [FK_Niv_Intillegence_Chatbot_Messages_Niv_Intelligence_Chatbot_Conversations]
GO
