/****** Object:  UserDefinedFunction [dbo].[fn_GetSocietyKYCStatus_JSON]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- ============================================================================
-- Author:       Venkatesh Battina
-- Created:      Venkata Ramana
-- Create date:  2026-08-25
-- Modified:     
-- Modified:     
-- Description:  Returns a consolidated KYC status snapshot for a single
--               society (identified by @SocId) as a single JSON object.
--               Combines three previously separate result sets into one
--               JSON payload:
--                 1. System-wide count of mandatory vs optional KYC
--                    document types (from the master table).
--                 2. Per-document detail (name, description, upload
--                    info, status) for documents belonging to @SocId.
--                 3. A single-row status summary (Verified /
--                    Awaiting_Review / Needs_Attention counts) for
--                    @SocId.
--
-- Returns:      NVARCHAR(MAX) — a single JSON object shaped like:
--               {
--                 "Required_Documents": "5 (Required) + 2 (Optional)",
--                 "Documents": [
--                   {
--                     "document_name": "PAN Card",
--                     "description": "Society PAN document",
--                     "Document_Details": "https://.../pan.pdf. uploaded 24/08/2026",
--                     "KYC_Status": "Approved"
--                   },
--                   ...
--                 ],
--                 "Status_Summary": {
--                   "Verified": 3,
--                   "Awaiting_Review": 1,
--                   "Needs_Attention": 1
--                 }
--               }
--
-- Usage:        SELECT dbo.fn_GetSocietyKYCStatus_JSON(1) AS KYC_Json;
--
-- Notes:        - Uses WITH (NOLOCK) throughout for read performance on
--                 what is expected to be a reporting/dashboard query;
--                 be aware this can read uncommitted data.
--               - Only documents where the master record is_active = 'A'
--                 are considered "current" and included in every section
--                 that references document status, for consistency.
--               - JSON_QUERY() is required around each nested FOR JSON
--                 sub-select so SQL Server embeds it as raw JSON rather
--                 than escaping it as a plain string.
-- ============================================================================
CREATE FUNCTION [dbo].[fn_GetSocietyKYCStatus_JSON]
(
    @SocId INT      -- Society ID to fetch KYC document/status details for
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    DECLARE @Result NVARCHAR(MAX);
    SELECT @Result = (
        SELECT
            -- ------------------------------------------------------------
            -- SECTION 1: Required_Documents (string)
            -- Counts how many active document TYPES in the master table
            -- are mandatory ('Y') vs optional ('N'). This is system-wide,
            -- not filtered by @SocId, because Niv_KYC_Document_Master has
            -- no soc_id column — it defines document TYPES, not a
            -- society's submissions.
            --
            -- BUGFIX: each SUM/CAST is wrapped in ISNULL(..., '0').
            -- Without this, if SUM() ever returns NULL (e.g. zero
            -- matching rows), the '+' string concatenation would null
            -- out the ENTIRE Required_Documents value.
            -- ------------------------------------------------------------
            (
                SELECT
                    ISNULL(CAST(SUM(CASE WHEN is_mandatory = 'Y' THEN 1 ELSE 0 END) AS VARCHAR(10)), '0')
                    + ' (Required) + ' +
                    ISNULL(CAST(SUM(CASE WHEN is_mandatory = 'N' THEN 1 ELSE 0 END) AS VARCHAR(10)), '0')
                    + ' (Optional)'
                FROM Niv_KYC_Document_Master WITH (NOLOCK)
                WHERE is_active = 'A'          -- only count currently-active document types
            ) AS Required_Documents,
            -- ------------------------------------------------------------
            -- SECTION 2: Documents (JSON array)
            -- One row per KYC document submitted by the given society,
            -- joined to the master table to pull display name/description
            -- and to enforce that only active document types are shown.
            --
            -- BUGFIX: @SocId parameter used instead of a hardcoded value.
            -- BUGFIX: WITH (NOLOCK) added to the transactional table (d)
            -- to match the hint already present on the master table (m).
            -- CONCAT() is used (not '+') for Document_Details because
            -- CONCAT treats NULL arguments as empty strings, so a missing
            -- document_url or uploaded_on won't null out the whole field.
            -- ------------------------------------------------------------
            JSON_QUERY((
                SELECT
                    m.document_name_id,
                    m.document_name,
                    CAST(m.description AS VARCHAR(MAX)) AS description,
                    CONCAT(
                        
                        d.document_url,
                        '. uploaded ',
                        CONVERT(VARCHAR(10), d.uploaded_on, 105)   -- dd/mm/yy display format
                    ) AS Document_Details,
                    CASE
                        WHEN d.status = 'N' THEN 'Not Uploaded'
                        WHEN d.status = 'A' THEN 'Approved'
                        WHEN d.status = 'R' THEN 'Rejected'
                        WHEN d.status = 'P' THEN 'Verification Pending'
                        WHEN d.status = 'I' THEN 'Verification In Progress'
                        ELSE 'Unknown'                              -- catch-all for unexpected status codes
                    END AS KYC_Status,
                    Case when cast(reject_reason as varchar(max)) = 'N.A.' then '' else reject_reason end as Rejection_Reason
                FROM NIV_Society_KYC_Documents AS d WITH (NOLOCK)
                INNER JOIN Niv_KYC_Document_Master AS m WITH (NOLOCK)
                    ON d.document_name_id = m.document_name_id
                WHERE m.is_active = 'A'        -- only show currently-active document types
                  AND d.soc_id = @SocId         -- scoped to the requested society
                FOR JSON PATH                   -- produces a JSON array of document objects
            )) AS Documents,
            -- ------------------------------------------------------------
            -- SECTION 3: Status_Summary (single JSON object)
            -- Aggregate counts of the same society's documents, bucketed
            -- into three high-level states for a dashboard-style view.
            --
            -- BUGFIX: original query used SUM(...) OVER() with no
            -- GROUP BY, which repeats the same summary once per detail
            -- row instead of returning one row. Replaced with plain
            -- SUM() (no OVER), which naturally collapses to a single row.
            -- BUGFIX: joined to master + filtered is_active = 'A' so
            -- these counts stay consistent with the Documents array
            -- above (previously this section silently included documents
            -- tied to inactive/retired master records).
            -- BUGFIX: @SocId parameter used instead of a hardcoded value.
            -- WITHOUT_ARRAY_WRAPPER forces this to serialize as a single
            -- JSON object {} rather than an array [ {} ].
            -- ------------------------------------------------------------
            JSON_QUERY((
                SELECT
                    SUM(CASE WHEN d.status = 'A' THEN 1 ELSE 0 END) AS Verified,
                    SUM(CASE WHEN d.status IN ('P','I') THEN 1 ELSE 0 END) AS Awaiting_Review,
                    SUM(CASE WHEN d.status IN ('N','R') THEN 1 ELSE 0 END) AS Needs_Attention
                FROM NIV_Society_KYC_Documents AS d WITH (NOLOCK)
                INNER JOIN Niv_KYC_Document_Master AS m WITH (NOLOCK)
                    ON d.document_name_id = m.document_name_id
                WHERE m.is_active = 'A'
                  AND d.soc_id = @SocId
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            )) AS Status_Summary
        -- Outer FOR JSON: combines the three keys above into ONE JSON
        -- object rather than an array containing one object.
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    RETURN @Result;
END
GO
