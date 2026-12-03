/****** Object:  UserDefinedFunction [dbo].[fn_GetOwnerPetsJson]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  2026-11-01
-- Modified by:  
-- Modified date:
-- Description:  Returns all active pets belonging to a given owner as a
--               single JSON document. Pet type name and breed name are
--               resolved through joins, so the caller needs only one call
--               instead of three separate queries.
--
-- Parameters:
--   @owner_id   INT   Owner identifier (must be a positive, non-null value)
--
-- Returns:      NVARCHAR(MAX) - JSON response envelope
--
--   Success (HTTP 200 equivalent):
--   {
--     "success": true,
--     "message": "Pets retrieved successfully.",
--     "data": {
--       "ownerId": 216,
--       "totalCount": 2,
--       "animals": [
--         {
--           "petId": 101, "petTypeId": 1, "petTypeName": "Dog",
--           "breedId": 2, "breedName": "Labrador", "petName": "Max",
--           "microchipNo": "985112345678901",
--           "photoUrl": "https://.../max.jpg", "colour": "Golden"
--         }
--       ]
--     },
--     "error": null
--   }
--
--   Validation failure (HTTP 400 equivalent):
--   {
--     "success": false,
--     "message": "Invalid owner id.",
--     "data": null,
--     "error": { "code": "INVALID_OWNER_ID", "details": "..." }
--   }
--
-- Dependencies: dbo.NIV_Pets, dbo.NIV_Pet_Breeds, dbo.NIV_Pet_Types
--
-- Usage:        SELECT dbo.fn_GetOwnerPetsJson(216) AS response;
--
-- Requires:     SQL Server 2016 SP1 or later (CREATE OR ALTER, FOR JSON)
--
-- Change log:
-- ---------------------------------------------------------------------
-- Date         Author            Description
-- ---------------------------------------------------------------------
-- 2026-11-01   Venkata Ramana    Initial version. Merged three queries
--                                into one, added JSON response envelope.
--
-- =============================================
CREATE   FUNCTION [dbo].[fn_GetOwnerPetsJson]
(
    @owner_id INT
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    -- -----------------------------------------------------------------
    -- Variable declarations
    -- -----------------------------------------------------------------
    DECLARE @animals     NVARCHAR(MAX);   -- JSON array of pets
    DECLARE @total_count INT;             -- number of pets returned
    DECLARE @response    NVARCHAR(MAX);   -- final JSON envelope
    -- -----------------------------------------------------------------
    -- Step 1: Validate input
    -- A NULL or non-positive owner id can never match a record, so return
    -- a structured error instead of a misleading empty result.
    -- -----------------------------------------------------------------
    IF @owner_id IS NULL OR @owner_id <= 0
    BEGIN
        SET @response =
        (
            SELECT
                CAST(0 AS BIT)                         AS success,
                N'Invalid owner id.'                   AS message,
                CAST(NULL AS NVARCHAR(MAX))            AS data,
                JSON_QUERY
                (
                    (
                        SELECT
                            N'INVALID_OWNER_ID'                       AS code,
                            N'ownerId must be a positive integer.'    AS details
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                    )
                )                                      AS error
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
        RETURN @response;
    END;
    -- -----------------------------------------------------------------
    -- Step 2: Build the pets array
    -- LEFT JOINs keep a pet in the result even when its breed or type
    -- is missing or inactive (the name is then returned as null).
    -- Active filters on the joined tables sit in the ON clause so they
    -- do not turn the LEFT JOIN into an INNER JOIN.
    -- -----------------------------------------------------------------
    SET @animals =
    (
        SELECT
            p.pet_id          AS petId,
            p.pet_type_id     AS petTypeId,
            t.pet_type_name   AS petTypeName,
            p.breed_id        AS breedId,
            b.breed_name      AS breedName,
            p.pet_name        AS petName,
            p.microchip_no    AS microchipNo,
            p.photo_url       AS photoUrl,
            p.colour          AS colour
        FROM dbo.NIV_Pets AS p WITH (NOLOCK)
        LEFT JOIN dbo.NIV_Pet_Breeds AS b WITH (NOLOCK)
               ON b.breed_id  = p.breed_id
              AND b.is_active = 'A'
        LEFT JOIN dbo.NIV_Pet_Types AS t WITH (NOLOCK)
               ON t.pet_type_id = p.pet_type_id
              AND t.is_active   = 'A'
        WHERE p.owner_id  = @owner_id
          AND p.is_active = 'A'
        ORDER BY p.pet_id                                  -- deterministic ordering
        FOR JSON PATH, INCLUDE_NULL_VALUES                 -- keep keys consistent
    );
    -- FOR JSON returns NULL when there are no rows; normalize to an empty array
    SET @animals = ISNULL(@animals, N'[]');
    -- -----------------------------------------------------------------
    -- Step 3: Count the pets from the JSON itself so the count always
    -- matches the array (no second table read).
    -- -----------------------------------------------------------------
    SET @total_count = (SELECT COUNT(*) FROM OPENJSON(@animals));
    -- -----------------------------------------------------------------
    -- Step 4: Build the standard response envelope
    -- Empty results are still a successful call (success = true,
    -- animals = []), which is the common REST convention.
    -- -----------------------------------------------------------------
    SET @response =
    (
        SELECT
            CAST(1 AS BIT)                                 AS success,
            CASE
                WHEN @total_count = 0
                    THEN N'No pets found for the given owner.'
                ELSE N'Pets retrieved successfully.'
            END                                            AS message,
            JSON_QUERY
            (
                (
                    SELECT
                        @owner_id               AS ownerId,
                        @total_count            AS totalCount,
                        JSON_QUERY(@animals)    AS animals
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                )
            )                                              AS data,
            CAST(NULL AS NVARCHAR(MAX))                    AS error
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    RETURN @response;
END
GO
