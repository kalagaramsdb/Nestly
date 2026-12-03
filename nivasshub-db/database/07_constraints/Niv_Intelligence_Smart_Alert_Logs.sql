-- Defaults / foreign keys / check constraints for [dbo].[Niv_Intelligence_Smart_Alert_Logs]
ALTER TABLE [dbo].[Niv_Intelligence_Smart_Alert_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Intelligence_Smart_Alert_Logs_Niv_Intelligence_Smart_Alert_Rule] FOREIGN KEY([rule_id])
REFERENCES [dbo].[Niv_Intelligence_Smart_Alert_Rule] ([smart_alert_rule_id])
GO

ALTER TABLE [dbo].[Niv_Intelligence_Smart_Alert_Logs] CHECK CONSTRAINT [FK_Niv_Intelligence_Smart_Alert_Logs_Niv_Intelligence_Smart_Alert_Rule]
GO
