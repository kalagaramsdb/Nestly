/****** Object:  UserDefinedFunction [dbo].[UFN_Get_Country_List_JSON]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkatesh Battina
-- Created:      Venkata Ramana
-- Create date:  2026-08-26
-- Modified by:  
-- Modified date:
-- Description:  Returns the list of active countries (calling code, name,
--               short code) as a plain JSON array, with India pinned to
--               the top of the list followed by the remaining countries
--               in alphabetical order.
--
--               NOTE: This function returns only the raw data array.
--               Callers are responsible for wrapping the result in any
--               response envelope (success/statusCode/message) and for
--               error handling, since functions cannot use TRY/CATCH,
--               transactions, or RAISERROR (Msg 443).
--
-- Returns:      NVARCHAR(MAX) JSON array, e.g.:
--               [
--                   { "callingCode": "+91", "countryName": "India", "shortCode": "IN" },
--                   ...
--               ]
--
-- Change Log:
-- -----------------------------------------------------------------------
-- Date          Author              Description
-- -----------------------------------------------------------------------
-- 2026-08-26    Venkata Ramana      Initial version.
-- 2026-08-26    Venkata Ramana      Removed TRY/CATCH: disallowed as a
--                                   side-effecting operator inside
--                                   functions (Msg 443).
-- 2026-08-26    Venkata Ramana      Removed response envelope
--                                   (success/statusCode/message) — this
--                                   will now be added by the calling
--                                   procedure. Function returns the plain
--                                   data array only.
--                                   Corrected column aliasing to camelCase
--                                   for consistency with API conventions.
--                                   Fixed indentation throughout.
-- =============================================
CREATE FUNCTION [dbo].[UFN_Get_Country_List_JSON]()
RETURNS NVARCHAR(MAX)
AS
BEGIN
    DECLARE @Json NVARCHAR(MAX);
    SELECT @Json = (
        SELECT
            country_calling_code AS callingCode,
            country_name         AS countryName,
            country_short_code   AS shortCode
        FROM Niv_Country_List WITH (NOLOCK)
        WHERE status = 'A'
        ORDER BY
            CASE
                WHEN country_short_code = 'IN' THEN 0
                ELSE 1
            END,
            country_name ASC
        FOR JSON PATH
    );
    RETURN ISNULL(@Json, '[]');
END
GO
