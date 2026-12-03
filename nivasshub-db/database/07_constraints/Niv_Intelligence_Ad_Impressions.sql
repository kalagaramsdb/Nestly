-- Defaults / foreign keys / check constraints for [dbo].[Niv_Intelligence_Ad_Impressions]
ALTER TABLE [dbo].[Niv_Intelligence_Ad_Impressions]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Intelligence_Ad_Impressions_Niv_Intelligence_Ad_Campaigns] FOREIGN KEY([campaign_id])
REFERENCES [dbo].[Niv_Intelligence_Ad_Campaigns] ([ad_campaign_id])
GO

ALTER TABLE [dbo].[Niv_Intelligence_Ad_Impressions] CHECK CONSTRAINT [FK_Niv_Intelligence_Ad_Impressions_Niv_Intelligence_Ad_Campaigns]
GO

ALTER TABLE [dbo].[Niv_Intelligence_Ad_Impressions]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Intelligence_Ad_Impressions_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
GO

ALTER TABLE [dbo].[Niv_Intelligence_Ad_Impressions] CHECK CONSTRAINT [FK_Niv_Intelligence_Ad_Impressions_Niv_Residents]
GO

ALTER TABLE [dbo].[Niv_Intelligence_Ad_Impressions]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Intelligence_Ad_Impressions_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Intelligence_Ad_Impressions] CHECK CONSTRAINT [FK_Niv_Intelligence_Ad_Impressions_Niv_Society_Registrations]
GO
