-- Defaults / foreign keys / check constraints for [dbo].[Niv_Otp_Verifications]
ALTER TABLE [dbo].[Niv_Otp_Verifications] ADD  DEFAULT ((0)) FOR [resend_count]
GO

ALTER TABLE [dbo].[Niv_Otp_Verifications]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Otp_Verifications_Niv_Users] FOREIGN KEY([user_id])
REFERENCES [dbo].[Niv_Users] ([id])
GO

ALTER TABLE [dbo].[Niv_Otp_Verifications] CHECK CONSTRAINT [FK_Niv_Otp_Verifications_Niv_Users]
GO
