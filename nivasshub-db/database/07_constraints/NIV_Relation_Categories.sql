-- Defaults / foreign keys / check constraints for [dbo].[NIV_Relation_Categories]
ALTER TABLE [dbo].[NIV_Relation_Categories] ADD  DEFAULT ((0)) FOR [sort_order]
GO

ALTER TABLE [dbo].[NIV_Relation_Categories] ADD  DEFAULT ('A') FOR [is_active]
GO
