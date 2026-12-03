-- Defaults / foreign keys / check constraints for [dbo].[Niv_Error_Log]
ALTER TABLE [dbo].[Niv_Error_Log] ADD  DEFAULT (getdate()) FOR [created_on]
GO
