-- Defaults / foreign keys / check constraints for [dbo].[NIV_Pet_Types]
ALTER TABLE [dbo].[NIV_Pet_Types] ADD  DEFAULT ('A') FOR [is_active]
GO

ALTER TABLE [dbo].[NIV_Pet_Types] ADD  DEFAULT (getdate()) FOR [created_on]
GO
