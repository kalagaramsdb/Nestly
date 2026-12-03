/****** Object:  UserDefinedFunction [dbo].[UFN_Get_Admin_User_KYC_Documents_JSON]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:          Venkata Ramana
-- Created By:      Venkata Ramana
-- Create Date:     2026-09-23
-- Modified By:     Venkata Ramana
-- Modified Date:   2026-09-23
-- Description:     Returns admin-facing KYC document records (pending 
--                   documents) for a user, enriched with related user 
--                   name, KYC document master details, and decrypted 
--                   society name, as a single JSON array. Returns an 
--                   empty JSON array '[]' when no records are found, 
--                   instead of NULL.
--
-- Returns:         NVARCHAR(MAX) -- JSON array of KYC document objects 
--                   (or '[]' if no matching records exist)
--
-- Change Log:
-- -------------------------------------------------------------------
-- Date          Author              Description
-- -------------------------------------------------------------------
-- 2026-09-23    Venkata Ramana      Initial version created.
-- 2026-09-23    Venkata Ramana      Added NULL handling to return an 
--                                   empty JSON array '[]' instead of 
--                                   NULL when no rows are found.
-- =============================================
CREATE   FUNCTION [dbo].[UFN_Get_Admin_User_KYC_Documents_JSON]()
RETURNS NVARCHAR(MAX)
AS
BEGIN
    DECLARE @Result NVARCHAR(MAX);
    -- NOTE: is_active = 'P' looks like a status code (Pending) rather 
    -- than a boolean active flag. Confirm whether this should instead 
    -- be status = 'P' AND is_active = 'Y' (or similar). Logic kept 
    -- unchanged pending confirmation.
    SET @Result = 
    (
        SELECT
            k.KYC_doc_id,
            k.user_id,
            k.soc_id,
            k.document_name_id,
            -- Flat document_name field, sourced from KYC document master
            (
                SELECT TOP 1
                    dm.document_name
                FROM Niv_KYC_Document_Master dm WITH (NOLOCK)
                WHERE dm.document_name_id = k.document_name_id
                  AND dm.is_active = 'A'
                ORDER BY dm.document_name_id
            ) AS document_name,
            -- document_url is of type TEXT (deprecated); FOR JSON does 
            -- not support TEXT/NTEXT/IMAGE directly, so it is cast 
            -- to VARCHAR(MAX)
            CONVERT(VARCHAR(MAX), k.document_url) AS document_url,
            CASE k.status
                WHEN 'P' THEN 'Document Pending'
                WHEN 'R' THEN 'Document Rejected'
                WHEN 'A' THEN 'Document Approved'
            END AS Document_Status,
            -- Nested object: user details (from Niv_Users, by user_id)
                        JSON_QUERY(
            (
                SELECT
                    u.name,
                    CASE u.user_type
                        WHEN 'U' THEN 'Owner of Unit'
                        WHEN 'R' THEN 'Resident of Unit'
                        WHEN 'T' THEN 'Tenant of Unit'
                    END AS user_type
                FROM Niv_Users u WITH (NOLOCK)
                WHERE u.id = k.user_id
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            )) AS user_details,
            -- Nested object: KYC document master details, by document_name_id
            -- (document_name excluded here to avoid duplicating the flat 
            -- field above -- normalized to remove redundant data)
            JSON_QUERY(
            (
                SELECT
                    dm.document_name_id,
                    dm.is_active
                FROM Niv_KYC_Document_Master dm WITH (NOLOCK)
                WHERE dm.document_name_id = k.document_name_id
                  AND dm.is_active = 'A'
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            )) AS document_master_details,
            -- Nested object: society details, by soc_id
            -- SECURITY NOTE: passphrase 'KTS' is hardcoded. Recommend 
            -- sourcing this from a secured configuration/key-management 
            -- store rather than embedding it in code.
            JSON_QUERY(
            (
                SELECT
                    CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE('KTS', sr.society_name)) AS society_name
                FROM Niv_Society_Registrations sr WITH (NOLOCK)
                WHERE sr.soc_id = k.soc_id
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            )) AS society_details
        FROM NIV_User_KYC_Documents k WITH (NOLOCK)
        WHERE k.is_active = 'P'
        FOR JSON PATH
    );
    -- Ensure the function never returns NULL to the caller;
    -- an empty JSON array is returned instead when no rows match
    RETURN ISNULL(@Result, '[]');
END
GO
