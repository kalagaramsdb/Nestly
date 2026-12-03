-- Defaults / foreign keys / check constraints for [dbo].[Niv_Resident_KYC]
ALTER TABLE [dbo].[Niv_Resident_KYC]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Resident_KYC_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
GO

ALTER TABLE [dbo].[Niv_Resident_KYC] CHECK CONSTRAINT [FK_Niv_Resident_KYC_Niv_Residents]
GO
