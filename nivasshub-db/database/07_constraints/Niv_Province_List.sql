-- Defaults / foreign keys / check constraints for [dbo].[Niv_Province_List]
ALTER TABLE [dbo].[Niv_Province_List]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Province_List_Niv_Country_List] FOREIGN KEY([country_id])
REFERENCES [dbo].[Niv_Country_List] ([country_code])
GO

ALTER TABLE [dbo].[Niv_Province_List] CHECK CONSTRAINT [FK_Niv_Province_List_Niv_Country_List]
GO
