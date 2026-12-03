-- Defaults / foreign keys / check constraints for [dbo].[NIV_Guard_Otp_Verifications]
ALTER TABLE [dbo].[NIV_Guard_Otp_Verifications] ADD  CONSTRAINT [DF_otp_is_used]  DEFAULT ((0)) FOR [is_used]
GO

ALTER TABLE [dbo].[NIV_Guard_Otp_Verifications] ADD  CONSTRAINT [DF_otp_attempts]  DEFAULT ((0)) FOR [attempts]
GO

ALTER TABLE [dbo].[NIV_Guard_Otp_Verifications] ADD  CONSTRAINT [DF_otp_resend_count]  DEFAULT ((0)) FOR [resend_count]
GO

ALTER TABLE [dbo].[NIV_Guard_Otp_Verifications] ADD  CONSTRAINT [DF_otp_created_on]  DEFAULT (getdate()) FOR [created_on]
GO
