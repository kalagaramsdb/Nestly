-- Defaults / foreign keys / check constraints for [dbo].[Niv_Intelligence_Onboarding_Checklist]
ALTER TABLE [dbo].[Niv_Intelligence_Onboarding_Checklist]  WITH CHECK ADD  CONSTRAINT [FK_NIv_Intelligence_Onboarding_Checklist_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Intelligence_Onboarding_Checklist] CHECK CONSTRAINT [FK_NIv_Intelligence_Onboarding_Checklist_Niv_Society_Registrations]
GO
