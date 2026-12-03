-- Defaults / foreign keys / check constraints for [dbo].[Niv_Password_Reset_Sessions]
ALTER TABLE [dbo].[Niv_Password_Reset_Sessions] ADD  CONSTRAINT [DF_Niv_Password_Reset_Sessions_Token]  DEFAULT (newid()) FOR [reset_token]
GO

ALTER TABLE [dbo].[Niv_Password_Reset_Sessions] ADD  CONSTRAINT [DF_Niv_Password_Reset_Sessions_IsUsed]  DEFAULT ((0)) FOR [is_used]
GO

ALTER TABLE [dbo].[Niv_Password_Reset_Sessions] ADD  CONSTRAINT [DF_Niv_Password_Reset_Sessions_CreatedOn]  DEFAULT (getdate()) FOR [created_on]
GO
