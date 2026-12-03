-- Defaults / foreign keys / check constraints for [dbo].[Niv_Intelligence_Usage_Metrics]
ALTER TABLE [dbo].[Niv_Intelligence_Usage_Metrics]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Intelligence_Usage_Metrics_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Intelligence_Usage_Metrics] CHECK CONSTRAINT [FK_Niv_Intelligence_Usage_Metrics_Niv_Society_Registrations]
GO
