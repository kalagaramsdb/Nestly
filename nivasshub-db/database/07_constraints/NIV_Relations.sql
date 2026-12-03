-- Defaults / foreign keys / check constraints for [dbo].[NIV_Relations]
ALTER TABLE [dbo].[NIV_Relations] ADD  DEFAULT ((0)) FOR [sort_order]
GO

ALTER TABLE [dbo].[NIV_Relations] ADD  DEFAULT ('A') FOR [is_active]
GO

ALTER TABLE [dbo].[NIV_Relations]  WITH CHECK ADD  CONSTRAINT [FK_NIV_Relations_Category] FOREIGN KEY([category_id])
REFERENCES [dbo].[NIV_Relation_Categories] ([category_id])
GO

ALTER TABLE [dbo].[NIV_Relations] CHECK CONSTRAINT [FK_NIV_Relations_Category]
GO
