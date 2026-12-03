-- Defaults / foreign keys / check constraints for [dbo].[Niv_Intelligence_Referrals]
ALTER TABLE [dbo].[Niv_Intelligence_Referrals]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Intelligence_Referrals_Niv_Intelligence_Society_Leads] FOREIGN KEY([referred_society_lead_id])
REFERENCES [dbo].[Niv_Intelligence_Society_Leads] ([society_lead_id])
GO

ALTER TABLE [dbo].[Niv_Intelligence_Referrals] CHECK CONSTRAINT [FK_Niv_Intelligence_Referrals_Niv_Intelligence_Society_Leads]
GO

ALTER TABLE [dbo].[Niv_Intelligence_Referrals]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Intelligence_Referrals_Niv_Residents] FOREIGN KEY([referred_resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
GO

ALTER TABLE [dbo].[Niv_Intelligence_Referrals] CHECK CONSTRAINT [FK_Niv_Intelligence_Referrals_Niv_Residents]
GO

ALTER TABLE [dbo].[Niv_Intelligence_Referrals]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Intelligence_Referrals_Niv_Residents1] FOREIGN KEY([referrer_resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
GO

ALTER TABLE [dbo].[Niv_Intelligence_Referrals] CHECK CONSTRAINT [FK_Niv_Intelligence_Referrals_Niv_Residents1]
GO
