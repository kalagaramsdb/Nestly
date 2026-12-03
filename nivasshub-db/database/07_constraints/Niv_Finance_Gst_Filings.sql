-- Defaults / foreign keys / check constraints for [dbo].[Niv_Finance_Gst_Filings]
ALTER TABLE [dbo].[Niv_Finance_Gst_Filings]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Finance_Gst_Filings_Niv_Society_Registrations] FOREIGN KEY([society_id])
REFERENCES [dbo].[Niv_Society_Registrations] ([soc_id])
GO

ALTER TABLE [dbo].[Niv_Finance_Gst_Filings] CHECK CONSTRAINT [FK_Niv_Finance_Gst_Filings_Niv_Society_Registrations]
GO
