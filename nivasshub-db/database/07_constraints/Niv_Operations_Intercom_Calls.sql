-- Defaults / foreign keys / check constraints for [dbo].[Niv_Operations_Intercom_Calls]
ALTER TABLE [dbo].[Niv_Operations_Intercom_Calls]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Intercom_Calls_Niv_Gate_Details] FOREIGN KEY([gate_id])
REFERENCES [dbo].[Niv_Gate_Details] ([gate_id])
ON DELETE SET NULL
GO

ALTER TABLE [dbo].[Niv_Operations_Intercom_Calls] CHECK CONSTRAINT [FK_Niv_Operations_Intercom_Calls_Niv_Gate_Details]
GO

ALTER TABLE [dbo].[Niv_Operations_Intercom_Calls]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Intercom_Calls_Niv_Units] FOREIGN KEY([unit_id])
REFERENCES [dbo].[Niv_Units] ([units_id])
ON DELETE SET NULL
GO

ALTER TABLE [dbo].[Niv_Operations_Intercom_Calls] CHECK CONSTRAINT [FK_Niv_Operations_Intercom_Calls_Niv_Units]
GO
