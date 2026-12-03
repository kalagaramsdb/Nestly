-- Defaults / foreign keys / check constraints for [dbo].[Niv_Community_Sos_Alerts]
ALTER TABLE [dbo].[Niv_Community_Sos_Alerts]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Sos_Alerts_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
GO

ALTER TABLE [dbo].[Niv_Community_Sos_Alerts] CHECK CONSTRAINT [FK_Niv_Community_Sos_Alerts_Niv_Residents]
GO

ALTER TABLE [dbo].[Niv_Community_Sos_Alerts]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Sos_Alerts_Niv_Staff_Details] FOREIGN KEY([resolved_by])
REFERENCES [dbo].[Niv_Staff_Details] ([staff_id])
GO

ALTER TABLE [dbo].[Niv_Community_Sos_Alerts] CHECK CONSTRAINT [FK_Niv_Community_Sos_Alerts_Niv_Staff_Details]
GO

ALTER TABLE [dbo].[Niv_Community_Sos_Alerts]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Community_Sos_Alerts_Niv_Units] FOREIGN KEY([unit_id])
REFERENCES [dbo].[Niv_Units] ([units_id])
GO

ALTER TABLE [dbo].[Niv_Community_Sos_Alerts] CHECK CONSTRAINT [FK_Niv_Community_Sos_Alerts_Niv_Units]
GO
