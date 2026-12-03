/****** Object:  StoredProcedure [dbo].[USP_Guard_Login_Get]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkatesh Battina
-- Created by:   Venkatesh Battina
-- Create date:  2026-10-24
-- Modified by:
-- Modified on:
-- Description:  Entry point for the Guard login screen. Returns the
--               countries and provinces JSON from dbo.FN_Guard_Login_Get.
--               On failure, returns the standard error envelope.
--
-- Parameters:   None
--
-- Returns:      Single row, single column "response" (JSON).
--
-- Usage:        EXEC dbo.USP_Guard_Login_Get;
--
-- Change log
-- ---------------------------------------------------------------
-- Date         Author            Description
-- ---------------------------------------------------------------
-- 2026-10-24   Venkata Ramana    Initial version.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Guard_Login_Get]
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @error_response NVARCHAR(MAX);   -- Error envelope, used only on failure
    BEGIN TRY
        -- Success path: the function returns the full envelope
        SELECT dbo.FN_Guard_Login_Get() AS response;
    END TRY
    BEGIN CATCH
        -- Log the real error here (for example, insert into an error log table).
        -- Do not return ERROR_MESSAGE() to the client, as it can expose internals.
        SET @error_response =
        (
            SELECT
                CAST(0 AS BIT)                                    AS [success],
                500                                               AS [statusCode],
                N'Unable to retrieve countries.'                  AS [message],
                JSON_QUERY(
                    (
                        SELECT ERROR_NUMBER() AS code
                        FOR JSON PATH
                    )
                )                                                 AS [errors],
                CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z' AS [meta.timestamp],
                N'1.0'                                            AS [meta.apiVersion]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );
        SELECT @error_response AS response;
    END CATCH
END
GO
