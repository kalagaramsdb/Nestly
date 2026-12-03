-- Defaults / foreign keys / check constraints for [dbo].[Niv_Operations_Visitor_Entry_Logs]
ALTER TABLE [dbo].[Niv_Operations_Visitor_Entry_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Visitor_Entry_Logs_Niv_Gate_Details] FOREIGN KEY([gate_id])
REFERENCES [dbo].[Niv_Gate_Details] ([gate_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Entry_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Visitor_Entry_Logs_Niv_Gate_Details]
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Entry_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Visitor_Entry_Logs_Niv_Operations_Visitors] FOREIGN KEY([visitor_id])
REFERENCES [dbo].[Niv_Operations_Visitors] ([visitor_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Entry_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Visitor_Entry_Logs_Niv_Operations_Visitors]
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Entry_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Visitor_Entry_Logs_Niv_Operations_Visitors_Pre_Approvals] FOREIGN KEY([pre_approval_id])
REFERENCES [dbo].[Niv_Operations_Visitors_Pre_Approvals] ([visitor_preapproved_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Entry_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Visitor_Entry_Logs_Niv_Operations_Visitors_Pre_Approvals]
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Entry_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Visitor_Entry_Logs_Niv_Residents] FOREIGN KEY([host_resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Entry_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Visitor_Entry_Logs_Niv_Residents]
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Entry_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Visitor_Entry_Logs_Niv_Society_Registrations] FOREIGN KEY([soc_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Entry_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Visitor_Entry_Logs_Niv_Society_Registrations]
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Entry_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Visitor_Entry_Logs_Niv_Staff_Details] FOREIGN KEY([entry_guard_id])
REFERENCES [dbo].[Niv_Staff_Details] ([staff_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Entry_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Visitor_Entry_Logs_Niv_Staff_Details]
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Entry_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Visitor_Entry_Logs_Niv_Staff_Details1] FOREIGN KEY([exit_guard_id])
REFERENCES [dbo].[Niv_Staff_Details] ([staff_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Entry_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Visitor_Entry_Logs_Niv_Staff_Details1]
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Entry_Logs]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Visitor_Entry_Logs_Niv_Units] FOREIGN KEY([unit_id])
REFERENCES [dbo].[Niv_Units] ([units_id])
GO

ALTER TABLE [dbo].[Niv_Operations_Visitor_Entry_Logs] CHECK CONSTRAINT [FK_Niv_Operations_Visitor_Entry_Logs_Niv_Units]
GO
