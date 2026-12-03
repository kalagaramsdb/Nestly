/****** Object:  UserDefinedFunction [dbo].[fn_Get_Visitor_Categories_Json]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-11-11
-- Modified:    Venkata Ramana
-- Modified:    Venkata Ramana
-- Modified:    Venkata Ramana (2026-11-18)
-- Modified:    Venkata Ramana (2026-11-19)
-- Description: Retrieves visitor categories filtered by status code
--              (default 'A' = Active), along with the active food
--              delivery companies, cab companies and domestic help
--              companies, and returns them as a JSON response
--              envelope. Reads use the default READ COMMITTED
--              isolation level to avoid dirty reads.
--
-- Parameters:  @status_code CHAR(1) - Status filter for visitor
--                                     categories. Default is 'A'.
--                                     Must exist in
--                                     dbo.Niv_Operations_Status_Master.
--                                     Food delivery, cab and domestic
--                                     help companies are always
--                                     filtered on 'A'.
--
-- Returns:     NVARCHAR(MAX) - JSON document:
--              {
--                  "status"  : "success" | "error",
--                  "code"    : 200 | 204 | 400,
--                  "message" : "<description>",
--                  "count"   : <number of visitor category records>,
--                  "data"    : [ { "cat_id": 1, "cat_name": "..." } ],
--                  "food_delivery_companies" : [
--                      { "food_delivery_company_id": 1,
--                        "delivry_company_name": "...",
--                        "icon_image": "..." } ],
--                  "cab_companies" : [
--                      { "cab_company_id": 1,
--                        "company_name": "...",
--                        "icon_image": "..." } ],
--                  "domestic_help_companies" : [
--                      { "domestic_Help_Company_ID": 1,
--                        "Company_Name": "...",
--                        "icon_image": "..." } ]
--              }
--
-- Usage:       SELECT dbo.fn_Get_Visitor_Categories_Json(DEFAULT);
--              SELECT dbo.fn_Get_Visitor_Categories_Json('A');
--
-- Notes:       - "code" and "count" reflect visitor categories only.
--              - All company arrays are always returned (empty [] if
--                no active rows, or on a 400 response).
--
-- Change log:
-- ---------------------------------------------------------------------
-- Date         Author            Description
-- ---------------------------------------------------------------------
-- 2026-11-11   Venkata Ramana    Initial version.
--                                - Removed WITH (NOLOCK) to prevent dirty reads.
--                                - Added schema prefix (dbo).
--                                - Replaced hard-coded status with parameter.
--                                - Added input validation.
--                                - Standardized JSON response envelope.
--                                - Normalized schema to BCNF (status master).
-- 2026-11-18   Venkata Ramana    - Added food_delivery_companies array
--                                  (dbo.NIV_Food_Delivery_Companies_List).
--                                - Added cab_companies array
--                                  (dbo.NIV_Cab_Company).
--                                - Added both arrays (empty) to the 400
--                                  response so the envelope shape is
--                                  consistent.
-- 2026-11-19   Venkata Ramana    - Added domestic_help_companies array
--                                  (dbo.NIV_Domestic_Help_Company),
--                                  ordered by domestic_Help_Company_ID.
--                                - Added the array (empty) to the 400
--                                  response.
--                                - NOLOCK not carried over (default
--                                  READ COMMITTED, per function policy).
-- ---------------------------------------------------------------------
-- =============================================
CREATE FUNCTION [dbo].[fn_Get_Visitor_Categories_Json]
(
    @status_code CHAR(1) = 'A'
)
RETURNS NVARCHAR(MAX)
WITH SCHEMABINDING
AS
BEGIN
    DECLARE @result NVARCHAR(MAX);
    DECLARE @count  INT;
    -- Validate input: null or blank status code is a bad request (400).
    -- All array properties are returned empty to keep the envelope shape.
    IF @status_code IS NULL OR LTRIM(RTRIM(@status_code)) = ''
    BEGIN
        SET @result =
        (
            SELECT
                'error'                       AS [status],
                400                           AS [code],
                'Status code is required.'    AS [message],
                0                             AS [count],
                JSON_QUERY('[]')              AS [data],
                JSON_QUERY('[]')              AS [food_delivery_companies],
                JSON_QUERY('[]')              AS [cab_companies],
                JSON_QUERY('[]')              AS [domestic_help_companies]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );
        RETURN @result;
    END;
    -- Count matching visitor categories to determine success (200)
    -- or no content (204). Company arrays do not affect this code.
    SELECT @count = COUNT(1)
    FROM dbo.Niv_Operations_Visitor_Categories AS vc
    WHERE vc.status = @status_code;
    -- Build the standard JSON response envelope
    SET @result =
    (
        SELECT
            'success'                         AS [status],
            CASE WHEN @count > 0 THEN 200
                 ELSE 204
            END                               AS [code],
            CASE WHEN @count > 0 THEN 'Records retrieved successfully.'
                 ELSE 'No records found.'
            END                               AS [message],
            @count                            AS [count],
            -- Array 1: visitor categories (filtered by @status_code).
            -- JSON_QUERY embeds the nested JSON as an array, not an
            -- escaped string. ISNULL returns [] when no rows match.
            JSON_QUERY
            (
                ISNULL
                (
                    (
                        SELECT
                            vc.cat_id         AS cat_id,
                            vc.cat_name       AS cat_name
                        FROM dbo.Niv_Operations_Visitor_Categories AS vc
                        WHERE vc.status = @status_code
                        ORDER BY vc.cat_name
                        FOR JSON PATH
                    ),
                    '[]'
                )
            )                                 AS [data],
            -- Array 2: active food delivery companies (status = 'A').
            -- Column name 'delivry_company_name' matches the table's
            -- spelling.
            JSON_QUERY
            (
                ISNULL
                (
                    (
                        SELECT
                            fd.food_delivery_company_id AS food_delivery_company_id,
                            fd.delivry_company_name     AS delivry_company_name,
                            fd.icon_image               AS icon_image
                        FROM dbo.NIV_Food_Delivery_Companies_List AS fd
                        WHERE fd.status = 'A'
                        FOR JSON PATH
                    ),
                    '[]'
                )
            )                                 AS [food_delivery_companies],
            -- Array 3: active cab companies (status = 'A').
            JSON_QUERY
            (
                ISNULL
                (
                    (
                        SELECT
                            cc.cab_company_id AS cab_company_id,
                            cc.company_name   AS company_name,
                            cc.icon_image     AS icon_image
                        FROM dbo.NIV_Cab_Company AS cc
                        WHERE cc.status = 'A'
                        FOR JSON PATH
                    ),
                    '[]'
                )
            )                                 AS [cab_companies],
            -- Array 4: active domestic help companies (status = 'A'),
            -- ordered by company id.
            JSON_QUERY
            (
                ISNULL
                (
                    (
                        SELECT
                            dh.domestic_Help_Company_ID AS domestic_Help_Company_ID,
                            dh.Company_Name             AS Company_Name,
                            dh.icon_image               AS icon_image
                        FROM dbo.NIV_Domestic_Help_Company AS dh
                        WHERE dh.status = 'A'
                        ORDER BY dh.domestic_Help_Company_ID
                        FOR JSON PATH
                    ),
                    '[]'
                )
            )                                 AS [domestic_help_companies]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    RETURN @result;
END;
GO
