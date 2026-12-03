-- Defaults / foreign keys / check constraints for [dbo].[NIV_Staff_Otp_Verifications]
ALTER TABLE [dbo].[NIV_Staff_Otp_Verifications] ADD  CONSTRAINT [DF_NIV_Staff_Otp_Verifications_is_used]  DEFAULT ((0)) FOR [is_used]
GO

ALTER TABLE [dbo].[NIV_Staff_Otp_Verifications] ADD  CONSTRAINT [DF_NIV_Staff_Otp_Verifications_attempts]  DEFAULT ((0)) FOR [attempts]
GO

ALTER TABLE [dbo].[NIV_Staff_Otp_Verifications] ADD  CONSTRAINT [DF_NIV_Staff_Otp_Verifications_resend_count]  DEFAULT ((0)) FOR [resend_count]
GO

ALTER TABLE [dbo].[NIV_Staff_Otp_Verifications] ADD  CONSTRAINT [DF_NIV_Staff_Otp_Verifications_created_on]  DEFAULT (getdate()) FOR [created_on]
GO
