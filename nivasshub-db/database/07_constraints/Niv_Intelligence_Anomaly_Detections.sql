-- Defaults / foreign keys / check constraints for [dbo].[Niv_Intelligence_Anomaly_Detections]
ALTER TABLE [dbo].[Niv_Intelligence_Anomaly_Detections]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Intelligence_Anomaly_Detections_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Intelligence_Anomaly_Detections] CHECK CONSTRAINT [FK_Niv_Intelligence_Anomaly_Detections_Niv_Society_Registrations]
GO
