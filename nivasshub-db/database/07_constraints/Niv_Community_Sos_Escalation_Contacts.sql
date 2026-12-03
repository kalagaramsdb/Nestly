-- Defaults / foreign keys / check constraints for [dbo].[Niv_Community_Sos_Escalation_Contacts]
ALTER TABLE [dbo].[Niv_Community_Sos_Escalation_Contacts]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Sos_Escalation_Contacts_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Community_Sos_Escalation_Contacts] CHECK CONSTRAINT [FK_Niv_Community_Sos_Escalation_Contacts_Niv_Society_Registrations]
GO
