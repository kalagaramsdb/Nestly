-- Defaults / foreign keys / check constraints for [dbo].[Niv_Users]
ALTER TABLE [dbo].[Niv_Users] ADD  DEFAULT ('Y') FOR [login_Access]
GO

ALTER TABLE [dbo].[Niv_Users]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Users_Niv_Societies] FOREIGN KEY([soc_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Users] CHECK CONSTRAINT [FK_Niv_Users_Niv_Societies]
GO
