/****** Object:  UserDefinedFunction [dbo].[NIV_fn_Breed_By_Type]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  22-Oct-2026
-- Modified by: Venkata Ramana
-- Modified date: 22- OCT - 2026
-- Description:  Returns the active pet types with their active breeds
--               as a JSON response. If @pet_type is NULL or empty,
--               all active pet types are returned. Otherwise the
--               result is filtered by pet type code or pet type ID.
--
-- Parameters:   @pet_type  VARCHAR(30)  (optional)
--                   NULL / ''   : all active pet types
--                   'DOG'       : filter by pet_type_code (case-insensitive)
--                   '1'         : filter by pet_type_id
--
-- Returns:      NVARCHAR(MAX)  JSON object
--               {
--                   "success"    : true | false,
--                   "statusCode" : 200 | 404,
--                   "message"    : "<text>",
--                   "data"       : [
--                       {
--                           "petTypeId"   : 1,
--                           "petTypeCode" : "DOG",
--                           "petTypeName" : "Dog",
--                           "breeds"      : [
--                               { "breedId": 1, "breedName": "Beagle" }
--                           ]
--                       }
--                   ],
--                   "meta"       : { "totalRecords": 1 }
--               }
--
-- Dependencies: dbo.NIV_Pet_Types, dbo.NIV_Pet_Breeds
-- Requirements: SQL Server 2016 or later (FOR JSON, OPENJSON)
--
-- Usage:        SELECT dbo.NIV_fn_Breed_By_Type(NULL);
--               SELECT dbo.NIV_fn_Breed_By_Type('DOG');
--               SELECT dbo.NIV_fn_Breed_By_Type('1');
--
-- Change Log:
-- ---------------------------------------------------------------------
-- Date          Modified by       Description
-- ---------------------------------------------------------------------
-- 22-Oct-2026   Venkata Ramana    Initial version
-- =============================================
CREATE   FUNCTION [dbo].[NIV_fn_Breed_By_Type]
(
    @pet_type VARCHAR(30) = NULL
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    -- -----------------------------------------
    -- Variable declarations
    -- -----------------------------------------
    DECLARE @pet_type_clean VARCHAR(30)   = NULLIF(LTRIM(RTRIM(@pet_type)), '');
    DECLARE @pet_type_id    BIGINT        = TRY_CAST(@pet_type_clean AS BIGINT);
    DECLARE @data           NVARCHAR(MAX);
    DECLARE @total_records  INT;
    DECLARE @success        BIT;
    DECLARE @status_code    INT;
    DECLARE @message        VARCHAR(200);
    DECLARE @result         NVARCHAR(MAX);
    -- -----------------------------------------
    -- Build the pet types with nested breeds
    -- -----------------------------------------
    SET @data =
    (
        SELECT
            t.pet_type_id   AS petTypeId,
            t.pet_type_code AS petTypeCode,
            t.pet_type_name AS petTypeName,
            JSON_QUERY(
                ISNULL(
                    (
                        SELECT
                            b.breed_id   AS breedId,
                            b.breed_name AS breedName
                        FROM dbo.NIV_Pet_Breeds b WITH (NOLOCK)
                        WHERE b.pet_type_id = t.pet_type_id
                          AND b.is_active   = 'A'
                        ORDER BY
                            CASE WHEN b.breed_name = 'Other' THEN 1 ELSE 0 END,
                            b.breed_name
                        FOR JSON PATH
                    ),
                    '[]'
                )
            ) AS breeds
        FROM dbo.NIV_Pet_Types t WITH (NOLOCK)
        WHERE t.is_active = 'A'
          AND (
                  @pet_type_clean IS NULL
               OR UPPER(t.pet_type_code) = UPPER(@pet_type_clean)
               OR t.pet_type_id          = @pet_type_id
              )
        ORDER BY t.pet_type_name
        FOR JSON PATH
    );
    SET @data          = ISNULL(@data, '[]');
    SET @total_records = (SELECT COUNT(*) FROM OPENJSON(@data));
    -- -----------------------------------------
    -- Derive status and message
    -- -----------------------------------------
    IF @pet_type_clean IS NOT NULL AND @total_records = 0
    BEGIN
        SET @success     = 0;
        SET @status_code = 404;
        SET @message     = 'No active pet type found for the given input.';
    END
    ELSE
    BEGIN
        SET @success     = 1;
        SET @status_code = 200;
        SET @message     = 'Pet types and breeds retrieved successfully.';
    END
    -- -----------------------------------------
    -- Build the final JSON response
    -- -----------------------------------------
    SET @result =
    (
        SELECT
            @success                                   AS success,
            @status_code                               AS statusCode,
            @message                                   AS message,
            JSON_QUERY(@data)                          AS data,
            JSON_QUERY(
                (
                    SELECT @total_records AS totalRecords
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                )
            )                                          AS meta
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    RETURN @result;
END
GO
