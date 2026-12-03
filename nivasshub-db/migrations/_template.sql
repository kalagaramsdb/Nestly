-- =============================================
-- Migration:   V<YYYY.MM.DD>.<NN>__<short_description>.sql
-- Author:
-- Date:
-- Ticket:
-- Description:
-- Rollback:    (how to undo this, or "n/a")
-- =============================================
-- Rules: re-runnable (IF NOT EXISTS / CREATE OR ALTER), never edit after merge.

BEGIN TRY
    BEGIN TRANSACTION;

    -- change goes here

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
