/****** Object:  UserDefinedFunction [dbo].[fn_GetStaffRolesAndSocieties_Json]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  2026-10-31
-- Modified by:  Venkata Ramana
-- Modified on:  2026-10-31
-- Description:  Returns master data as a JSON response:
--                 1. Active domestic staff roles          (all admins)
--                 2. Active KYC documents for user type DS (all admins)
--                 3. Active countries                      (all admins)
--                 4. Active society registrations          (admin 21 only)
--
-- Parameters:
--   @AdminId  INT  - Id of the admin making the request. Must be > 0.
--
-- Returns:      NVARCHAR(MAX) - JSON envelope:
--   {
--     "success"    : true | false,
--     "statusCode" : 200 | 400,
--     "message"    : "<text>",
--     "data"       : {
--         "staffRoles"    : [ { staffRoleId, roleCode, roleName, category, description } ],
--         "kycDocuments"  : [ { documentNameId, documentName, documentCode, description,
--                               countryCode, documentStatus, documentCountry } ],
--         "countries"     : [ { countryCode, countryName, countryCallingCode } ],
--         "societies"     : [ { societyId, societyName } ]   -- only when @AdminId = 21
--     },
--     "meta"       : { roleCount, kycDocumentCount, countryCount, societyCount },
--     "errors"     : [ { "field": "", "message": "" } ]     -- only on failure
--   }
--
-- Usage:
--   SELECT dbo.fn_GetStaffRolesAndSocieties_Json(21);  -- all four sections
--   SELECT dbo.fn_GetStaffRolesAndSocieties_Json(5);   -- all except societies
--
-- Change log:
--   Date        Author           Description
--   ----------  ---------------  ------------------------------------------------
--   2026-10-31  Venkata Ramana   Initial version (table-valued, mixed result set)
--   2026-10-31  Venkata Ramana   Converted to scalar function returning JSON;
--                                added response envelope, input validation,
--                                constants, JSON_QUERY for nested JSON.
--   2026-10-31  Venkata Ramana   Added KYC documents and country list (all admins).
--                                Counts now derived from the JSON arrays, which
--                                removes the duplicate COUNT queries.
--                                Fixed Document_Status returning NULL for
--                                non-mandatory documents (now 'Optional').
--                                Corrected "india" spelling/casing in the label.
-- =============================================
CREATE   FUNCTION [dbo].[fn_GetStaffRolesAndSocieties_Json]
(
    @AdminId INT
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    -- -----------------------------------------
    -- Constants
    -- -----------------------------------------
    DECLARE @SuperAdminId   INT          = 21;      -- Admin allowed to see societies
    DECLARE @ActiveFlag     CHAR(1)      = 'A';
    DECLARE @HeadOfficeSoc  INT          = 1;       -- Society excluded from listing
    DECLARE @KycUserType    CHAR(2)      = 'DS';    -- KYC documents user type
    DECLARE @IndiaCode      CHAR(2)      = 'IN';
    DECLARE @MandatoryFlag  CHAR(1)      = 'Y';
    DECLARE @Passphrase     NVARCHAR(50) = N'KTS';  -- TODO: move to a secured store
    -- -----------------------------------------
    -- Working variables
    -- -----------------------------------------
    DECLARE @RolesJson      NVARCHAR(MAX);
    DECLARE @KycJson        NVARCHAR(MAX);
    DECLARE @CountriesJson  NVARCHAR(MAX);
    DECLARE @SocietiesJson  NVARCHAR(MAX);
    -- -----------------------------------------
    -- Input validation
    -- -----------------------------------------
    IF @AdminId IS NULL OR @AdminId <= 0
    BEGIN
        RETURN N'{"success":false,"statusCode":400,"message":"Invalid request.",'
             + N'"data":null,"errors":[{"field":"adminId","message":"AdminId is required and must be greater than 0."}]}';
    END
    -- -----------------------------------------
    -- 1. Staff roles (all admins)
    -- -----------------------------------------
    SET @RolesJson =
    (
        SELECT  r.staff_role_id AS staffRoleId,
                r.role_code     AS roleCode,
                r.role_name     AS roleName,
                r.category      AS category,
                r.description   AS description
        FROM    dbo.NIV_Domestic_Staff_Role AS r WITH (NOLOCK)
        WHERE   r.is_active = @ActiveFlag
        ORDER BY r.display_order
        FOR JSON PATH
    );
    -- -----------------------------------------
    -- 2. KYC documents (all admins)
    -- -----------------------------------------
    SET @KycJson =
    (
        SELECT  k.document_name_id AS documentNameId,
                k.document_name    AS documentName,
                k.document_code    AS documentCode,
                k.description      AS description,
                k.country_code     AS countryCode,
                CASE WHEN k.is_mandatory = @MandatoryFlag
                     THEN N'Mandatory'
                     ELSE N'Optional'
                END                AS documentStatus,
                CASE WHEN k.country_code = @IndiaCode
                     THEN N'India'
                     ELSE N'All Countries Other Than India'
                END                AS documentCountry
        FROM    dbo.Niv_KYC_Document_Master AS k WITH (NOLOCK)
        WHERE   k.user_type = @KycUserType
          AND   k.is_active = @ActiveFlag
        ORDER BY k.document_name
        FOR JSON PATH
    );
    -- -----------------------------------------
    -- 3. Countries (all admins)
    -- -----------------------------------------
    SET @CountriesJson =
    (
        SELECT  c.country_code         AS countryCode,
                c.country_name         AS countryName,
                c.country_calling_code AS countryCallingCode
        FROM    dbo.Niv_Country_List AS c WITH (NOLOCK)
        WHERE   c.status = @ActiveFlag
        ORDER BY c.country_name
        FOR JSON PATH
    );
    -- -----------------------------------------
    -- 4. Societies (super admin only)
    -- -----------------------------------------
    IF @AdminId = @SuperAdminId
    BEGIN
        SET @SocietiesJson =
        (
            SELECT  s.soc_id AS societyId,
                    CONVERT(VARCHAR(200), DECRYPTBYPASSPHRASE(@Passphrase, s.society_name)) AS societyName
            FROM    dbo.Niv_Society_Registrations AS s WITH (NOLOCK)
            WHERE   s.soc_id   <> @HeadOfficeSoc
              AND   s.isactive  = @ActiveFlag
            ORDER BY s.created_on DESC
            FOR JSON PATH
        );
    END
    -- -----------------------------------------
    -- Build the response envelope
    -- -----------------------------------------
    RETURN
    (
        SELECT  CAST(1 AS BIT) AS success,
                200            AS statusCode,
                N'Data retrieved successfully.' AS message,
                JSON_QUERY(
                    (SELECT JSON_QUERY(ISNULL(@RolesJson,     N'[]')) AS staffRoles,
                            JSON_QUERY(ISNULL(@KycJson,       N'[]')) AS kycDocuments,
                            JSON_QUERY(ISNULL(@CountriesJson, N'[]')) AS countries,
                            -- NULL for non-super admins, so the key is omitted
                            JSON_QUERY(CASE WHEN @AdminId = @SuperAdminId
                                            THEN ISNULL(@SocietiesJson, N'[]')
                                       END) AS societies
                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
                ) AS data,
                JSON_QUERY(
                    (SELECT (SELECT COUNT(*) FROM OPENJSON(ISNULL(@RolesJson,     N'[]'))) AS roleCount,
                            (SELECT COUNT(*) FROM OPENJSON(ISNULL(@KycJson,       N'[]'))) AS kycDocumentCount,
                            (SELECT COUNT(*) FROM OPENJSON(ISNULL(@CountriesJson, N'[]'))) AS countryCount,
                            CASE WHEN @AdminId = @SuperAdminId
                                 THEN (SELECT COUNT(*) FROM OPENJSON(ISNULL(@SocietiesJson, N'[]')))
                            END AS societyCount
                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
                ) AS meta
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
END
GO
