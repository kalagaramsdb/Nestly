-- Defaults / foreign keys / check constraints for [dbo].[Niv_Webhook_Endpoints]
ALTER TABLE [dbo].[Niv_Webhook_Endpoints]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Webhook_Endpoints_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Webhook_Endpoints] CHECK CONSTRAINT [FK_Niv_Webhook_Endpoints_Niv_Society_Registrations]
GO
