-- Defaults / foreign keys / check constraints for [dbo].[Niv_Society_Tokens]
ALTER TABLE [dbo].[Niv_Society_Tokens] ADD  CONSTRAINT [DF__Niv_Socie__purpo__18F6A22A]  DEFAULT ('approval') FOR [purpose]
GO

ALTER TABLE [dbo].[Niv_Society_Tokens] ADD  CONSTRAINT [DF__Niv_Socie__statu__1ADEEA9C]  DEFAULT ('pending') FOR [status]
GO

ALTER TABLE [dbo].[Niv_Society_Tokens]  WITH CHECK ADD  CONSTRAINT [fk_society_tokens_society] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Society_Tokens] CHECK CONSTRAINT [fk_society_tokens_society]
GO
