-- Defaults / foreign keys / check constraints for [dbo].[Niv_Society_Registrations_Otp_Verifications]
ALTER TABLE [dbo].[Niv_Society_Registrations_Otp_Verifications]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Society_Registrations_Otp_Verifications_Niv_Society_Registrations] FOREIGN KEY([soc_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Society_Registrations_Otp_Verifications] CHECK CONSTRAINT [FK_Niv_Society_Registrations_Otp_Verifications_Niv_Society_Registrations]
GO
