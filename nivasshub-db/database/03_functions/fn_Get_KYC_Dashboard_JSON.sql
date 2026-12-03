/****** Object:  UserDefinedFunction [dbo].[fn_Get_KYC_Dashboard_JSON]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkatesh Battina
-- Created:      2026-08-31
-- Modified:     2026-08-31
-- Modified By:  Venkata Ramana
-- Description:  Returns a consolidated JSON payload for the Society KYC
--               onboarding dashboard, comprising:
--                 1. List of societies currently in the onboarding pipeline
--                    (with decrypted society names)
--                 2. List of KYC documents with human-readable status
--                 3. Summary counts (onboarding, pending, rejected, approved,
--                    and total documents)
--                 4. List of distinct statuses currently present in the
--                    KYC documents table (available_status)
--
-- Parameters:   None
--
-- Returns:      NVARCHAR(MAX) JSON object:
--               {
--                   "available_status": [...],
--                   "summary": { ... },
--                   "societies": [...],
--                   "kyc_documents": [...]
--               }
--
--               NOTE: Scalar functions in SQL Server do not support
--               TRY/CATCH, RAISERROR, or THROW. Error handling and any
--               HTTP-style status-code wrapping must be implemented in
--               the calling stored procedure that invokes this function.
--
-- Change Log:
-- -----------------------------------------------------------------------
-- Date         Author              Description
-- -----------  ------------------  ------------------------------------
-- 2026-08-31   Venkata Ramana      Initial version. Consolidated three
--                                  standalone queries into a single
--                                  scalar function returning JSON.
--                                  Fixed NULL-aggregate bug, NULL-date
--                                  bug, and de-duplication logic.
-- 2026-08-31   Venkata Ramana      Added Total_KYC_Documents count to
--                                  summary (matches kyc_documents array
--                                  filter). Added new top-level
--                                  available_status array listing the
--                                  distinct statuses currently present
--                                  in NIV_Society_KYC_Documents.
-- =============================================
CREATE FUNCTION [dbo].[fn_Get_KYC_Dashboard_JSON]()
RETURNS NVARCHAR(MAX)
AS
BEGIN
    -----------------------------------------------------------------
    -- Declarations
    -----------------------------------------------------------------
    DECLARE @Societies       NVARCHAR(MAX);
    DECLARE @KycDocuments    NVARCHAR(MAX);
    DECLARE @Summary         NVARCHAR(MAX);
    DECLARE @AvailableStatus NVARCHAR(MAX);
    DECLARE @Response        NVARCHAR(MAX);
    -----------------------------------------------------------------
    -- 1. Societies currently onboarding
    --    BUG FIX: Original subquery used "GROUP BY soc_id" purely to
    --    de-duplicate, which is misleading intent. Replaced with
    --    EXISTS for clarity and better query-plan performance.
    -----------------------------------------------------------------
    SELECT @Societies = (
        SELECT
            sr.soc_id,
            CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE('KTS', sr.society_name)) AS society_name
        FROM Niv_Society_Registrations sr WITH (NOLOCK)
        WHERE EXISTS (
            SELECT 1
            FROM NIV_Society_KYC_Documents kd WITH (NOLOCK)
            WHERE kd.soc_id = sr.soc_id
        )
        FOR JSON PATH
    );
    -----------------------------------------------------------------
    -- 2. KYC document details with readable status labels
    --    BUG FIX: Added ISNULL guard on uploaded_on to avoid NULL
    --    dates breaking downstream JSON consumers.
    -----------------------------------------------------------------
    SELECT @KycDocuments = (
        SELECT
            kd.KYC_doc_id,
            kd.soc_id,
            kd.document_name_id,
            dm.document_name,
            kd.document_url,
            CASE kd.status
                WHEN 'N' THEN 'Not Uploaded'
                WHEN 'A' THEN 'Approved'
                WHEN 'R' THEN 'Rejected'
                WHEN 'P' THEN 'Verification Pending'
                WHEN 'I' THEN 'Verification In Progress'
                ELSE 'Unknown'
            END AS KYC_Status,
            CONVERT(VARCHAR(10), ISNULL(kd.uploaded_on, ''), 105) AS uploaded_on
        FROM NIV_Society_KYC_Documents kd WITH (NOLOCK)
        INNER JOIN Niv_KYC_Document_Master dm WITH (NOLOCK)
            ON kd.document_name_id = dm.document_name_id
        WHERE dm.is_active = 'A' order by uploaded_on desc
        FOR JSON PATH
    );
    -----------------------------------------------------------------
    -- 3. Summary counts
    --    BUG FIX: SUM() over an empty result set returns NULL, not 0.
    --    Wrapped every aggregate in ISNULL(..., 0) so the JSON always
    --    returns numeric zeros instead of nulls.
    --    BUG FIX: Used COUNT(DISTINCT soc_id) to avoid inflated counts
    --    if a society has multiple related KYC document rows.
    --    ADDED: Total_KYC_Documents - total row count of the same
    --    filtered set used to build @KycDocuments above (joined to
    --    Niv_KYC_Document_Master with is_active = 'A'), so this number
    --    always matches the length of the kyc_documents array.
    -----------------------------------------------------------------
    SELECT @Summary = (
        SELECT
            ISNULL((
                SELECT COUNT(DISTINCT sr.soc_id)
                FROM Niv_Society_Registrations sr WITH (NOLOCK)
                WHERE EXISTS (
                    SELECT 1
                    FROM NIV_Society_KYC_Documents kd WITH (NOLOCK)
                    WHERE kd.soc_id = sr.soc_id
                )
            ), 0) AS Societies_onboarding,
            ISNULL((SELECT SUM(CASE WHEN status = 'P' THEN 1 ELSE 0 END) FROM NIV_Society_KYC_Documents WITH (NOLOCK)), 0) AS Documents_Awaiting_Review,
            ISNULL((SELECT SUM(CASE WHEN status = 'R' THEN 1 ELSE 0 END) FROM NIV_Society_KYC_Documents WITH (NOLOCK)), 0) AS Documents_Rejected,
            ISNULL((SELECT SUM(CASE WHEN status = 'A' THEN 1 ELSE 0 END) FROM NIV_Society_KYC_Documents WITH (NOLOCK)), 0) AS Documents_Approved,
            ISNULL((
                SELECT COUNT(*)
                FROM NIV_Society_KYC_Documents kd WITH (NOLOCK)
                INNER JOIN Niv_KYC_Document_Master dm WITH (NOLOCK)
                    ON kd.document_name_id = dm.document_name_id
                WHERE dm.is_active = 'A'
            ), 0) AS Total_KYC_Documents
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    -----------------------------------------------------------------
    -- 4. Available statuses
    --    NEW: Distinct list of statuses currently present in
    --    NIV_Society_KYC_Documents, with the same human-readable
    --    label mapping used in section 2. Only statuses that exist
    --    in the data will appear here.
    -----------------------------------------------------------------
    SELECT @AvailableStatus = (
        SELECT
            status AS KYC_Status_Code,
            CASE status
                WHEN 'N' THEN 'Not Uploaded'
                WHEN 'A' THEN 'Approved'
                WHEN 'R' THEN 'Rejected'
                WHEN 'P' THEN 'Verification Pending'
                WHEN 'I' THEN 'Verification In Progress'
                ELSE 'Unknown'
            END AS KYC_Status
        FROM NIV_Society_KYC_Documents WITH (NOLOCK)
        GROUP BY status
        FOR JSON PATH
    );
    -----------------------------------------------------------------
    -- Build final JSON object
    -----------------------------------------------------------------
    SET @Response =
        N'{"available_status":' + ISNULL(@AvailableStatus, '[]') +
        N',"summary":' + ISNULL(@Summary, '{}') +
        N',"societies":' + ISNULL(@Societies, '[]') +
        N',"kyc_documents":' + ISNULL(@KycDocuments, '[]') +
        N'}';
    RETURN @Response;
END;
GO
