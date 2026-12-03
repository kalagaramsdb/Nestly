-- Defaults / foreign keys / check constraints for [dbo].[Niv_User_Sessions]
ALTER TABLE [dbo].[Niv_User_Sessions]  WITH CHECK ADD  CONSTRAINT [FK_Niv_User_Sessions_Niv_Society_Registrations] FOREIGN KEY([soc_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_User_Sessions] CHECK CONSTRAINT [FK_Niv_User_Sessions_Niv_Society_Registrations]
GO

ALTER TABLE [dbo].[Niv_User_Sessions]  WITH CHECK ADD  CONSTRAINT [FK_Niv_User_Sessions_Niv_Users] FOREIGN KEY([userid])
REFERENCES [dbo].[Niv_Users] ([id])
GO

ALTER TABLE [dbo].[Niv_User_Sessions] CHECK CONSTRAINT [FK_Niv_User_Sessions_Niv_Users]
GO
