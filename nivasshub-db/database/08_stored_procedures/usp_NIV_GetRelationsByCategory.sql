/****** Object:  StoredProcedure [dbo].[usp_NIV_GetRelationsByCategory]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created By:   Venkata Ramana
-- Create date:  2026-10-21
-- Modified By:  Venkata Ramana
-- Modified date: 2026-10-21
-- Description:  Retrieves reference data for the relations screen as
--               two separate arrays in one JSON response:
--                 1. categories - active relation categories, each with
--                                 its active relations nested inside
--                                 (category -> relations).
--                 2. countries  - active countries with their calling
--                                 codes.
--
--               Categories and relations are ordered by their own
--               sort_order columns. Countries are ordered by name.
--
--               Only rows flagged as active are returned
--               (is_active = 'A' for relations and categories,
--               status = 'A' for countries).
--               A category with no active relations is still returned
--               with an empty "relations" array.
--
-- Parameters:   None
--
-- Returns:      A single-column result set (response) holding a JSON
--               document in the standard response envelope.
--
--               Success (HTTP 200):
--               {
--                   "status"  : "success",
--                   "code"    : 200,
--                   "message" : "Reference data retrieved successfully.",
--                   "data"    : {
--                       "categories": [
--                           {
--                               "categoryId"  : 1,
--                               "categoryCode": "FAM",
--                               "categoryName": "Family",
--                               "relations"   : [
--                                   { "relationCode": "FTH", "relationName": "Father" }
--                               ]
--                           }
--                       ],
--                       "countries": [
--                           {
--                               "countryCode"       : "IN",
--                               "countryName"       : "India",
--                               "countryCallingCode": "+91"
--                           }
--                       ]
--                   },
--                   "meta"    : {
--                       "totalCategories": 1,
--                       "totalRelations" : 1,
--                       "totalCountries" : 1,
--                       "generatedAt"    : "2026-10-21T10:00:00Z"
--                   },
--                   "errors"  : []
--               }
--
--               Failure (HTTP 500):
--               {
--                   "status"  : "error",
--                   "code"    : 500,
--                   "message" : "Unable to retrieve reference data.",
--                   "data"    : null,
--                   "errors"  : [ { "code": <ErrorNumber>, "message": "<ErrorMessage>" } ]
--               }
--
-- Notes:        WITH (NOLOCK) allows dirty reads. It is kept for
--               consistency with the existing queries; prefer READ
--               COMMITTED SNAPSHOT isolation if consistency matters.
--
-- Usage:        EXEC dbo.usp_NIV_GetRelationsByCategory;
--
-- Change Log
-- ---------------------------------------------------------------
-- Date        | Author         | Description
-- ---------------------------------------------------------------
-- 2026-10-21  | Venkata Ramana | Initial version.
-- 2026-10-21  | Venkata Ramana | Added separate "countries" array
--             |                | (Niv_Country_List) and totalCountries
--             |                | meta count.
-- ---------------------------------------------------------------
-- =============================================
CREATE   PROCEDURE [dbo].[usp_NIV_GetRelationsByCategory]
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @categories      NVARCHAR(MAX);
    DECLARE @countries       NVARCHAR(MAX);
    DECLARE @totalCategories INT;
    DECLARE @totalRelations  INT;
    DECLARE @totalCountries  INT;
    BEGIN TRY
        -- -----------------------------------------------------
        -- Build the nested category -> relations JSON array.
        -- JSON_QUERY keeps the inner array as JSON instead of an
        -- escaped string, and ISNULL guarantees "[]" (not a
        -- missing key) for categories without relations.
        -- -----------------------------------------------------
        SET @categories =
        (
            SELECT
                c.category_id       AS categoryId,
                c.category_code     AS categoryCode,
                c.category_name     AS categoryName,
                JSON_QUERY
                (
                    ISNULL
                    (
                        (
                            SELECT
                                r.relation_code AS relationCode,
                                r.relation_name AS relationName
                            FROM dbo.NIV_Relations AS r WITH (NOLOCK)
                            WHERE r.category_id = c.category_id
                              AND r.is_active   = 'A'
                            ORDER BY r.sort_order
                            FOR JSON PATH
                        ),
                        '[]'
                    )
                )                   AS relations
            FROM dbo.NIV_Relation_Categories AS c WITH (NOLOCK)
            WHERE c.is_active = 'A'
            ORDER BY c.sort_order
            FOR JSON PATH
        );
        -- -----------------------------------------------------
        -- Build the separate countries JSON array.
        -- -----------------------------------------------------
        SET @countries =
        (
            SELECT
                cl.country_code            AS countryCode,
                cl.country_name            AS countryName,
                cl.country_calling_code    AS countryCallingCode
            FROM dbo.Niv_Country_List AS cl WITH (NOLOCK)
            WHERE cl.status = 'A'
            ORDER BY cl.country_name
            FOR JSON PATH
        );
        -- -----------------------------------------------------
        -- Metadata counts
        -- -----------------------------------------------------
        SELECT @totalCategories = COUNT(*)
        FROM dbo.NIV_Relation_Categories WITH (NOLOCK)
        WHERE is_active = 'A';
        SELECT @totalRelations = COUNT(*)
        FROM dbo.NIV_Relations WITH (NOLOCK)
        WHERE is_active = 'A';
        SELECT @totalCountries = COUNT(*)
        FROM dbo.Niv_Country_List WITH (NOLOCK)
        WHERE status = 'A';
        -- -----------------------------------------------------
        -- Success response envelope
        -- -----------------------------------------------------
        SELECT
        (
            SELECT
                'success'                                       AS [status],
                200                                             AS [code],
                'Reference data retrieved successfully.'        AS [message],
                JSON_QUERY(ISNULL(@categories, '[]'))           AS [data.categories],
                JSON_QUERY(ISNULL(@countries,  '[]'))           AS [data.countries],
                @totalCategories                                AS [meta.totalCategories],
                @totalRelations                                 AS [meta.totalRelations],
                @totalCountries                                 AS [meta.totalCountries],
                FORMAT(SYSUTCDATETIME(), 'yyyy-MM-ddTHH:mm:ssZ') AS [meta.generatedAt],
                JSON_QUERY('[]')                                AS [errors]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        ) AS response;
    END TRY
    BEGIN CATCH
        -- -----------------------------------------------------
        -- Error response envelope
        -- -----------------------------------------------------
        SELECT
        (
            SELECT
                'error'                                         AS [status],
                500                                             AS [code],
                'Unable to retrieve reference data.'            AS [message],
                NULL                                            AS [data],
                JSON_QUERY
                (
                    (
                        SELECT
                            ERROR_NUMBER()  AS [code],
                            ERROR_MESSAGE() AS [message]
                        FOR JSON PATH
                    )
                )                                               AS [errors]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        ) AS response;
    END CATCH
END
GO
