-- Defaults / foreign keys / check constraints for [dbo].[Niv_Operations_Face_Unlock_Enrollments]
ALTER TABLE [dbo].[Niv_Operations_Face_Unlock_Enrollments]  WITH CHECK ADD  CONSTRAINT [FK_Niv_Operations_Face_Unlock_Enrollments_Niv_Residents] FOREIGN KEY([resident_id])
REFERENCES [dbo].[Niv_Residents] ([residents_id])
ON DELETE CASCADE
GO

ALTER TABLE [dbo].[Niv_Operations_Face_Unlock_Enrollments] CHECK CONSTRAINT [FK_Niv_Operations_Face_Unlock_Enrollments_Niv_Residents]
GO
