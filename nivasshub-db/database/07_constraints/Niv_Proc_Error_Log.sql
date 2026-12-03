-- Defaults / foreign keys / check constraints for [dbo].[Niv_Proc_Error_Log]
ALTER TABLE [dbo].[Niv_Proc_Error_Log] ADD  CONSTRAINT [DF_Niv_Proc_Error_Log_logged_on]  DEFAULT (sysutcdatetime()) FOR [logged_on]
GO
