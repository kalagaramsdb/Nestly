-- Defaults / foreign keys / check constraints for [dbo].[Niv_Society_Subscriptions]
ALTER TABLE [dbo].[Niv_Society_Subscriptions]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Society_Subscriptions_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Society_Subscriptions] CHECK CONSTRAINT [FK_Niv_Society_Subscriptions_Niv_Society_Registrations]
GO

ALTER TABLE [dbo].[Niv_Society_Subscriptions]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Society_Subscriptions_Niv_Subscription_Plans] FOREIGN KEY([plan_id])
REFERENCES [dbo].[Niv_Subscription_Plans] ([subscription_plan_id])
GO

ALTER TABLE [dbo].[Niv_Society_Subscriptions] CHECK CONSTRAINT [FK_Niv_Society_Subscriptions_Niv_Subscription_Plans]
GO
