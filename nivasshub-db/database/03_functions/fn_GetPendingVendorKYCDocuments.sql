/****** Object:  UserDefinedFunction [dbo].[fn_GetPendingVendorKYCDocuments]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:        Venkata Ramana
-- Created By:    Venkata Ramana
-- Create Date:   2026-10-24
-- Modified By:   Venkata Ramana
-- Modified Date: 2026-10-24
-- Description:   Returns all vendor KYC documents that are still pending
--                review (status = 'P'), newest upload first, as a JSON
--                envelope that can be returned directly by an API.
--
-- Parameters:    None
--
-- Returns:       NVARCHAR(MAX) - JSON object:
--                {
--                  "status"  : "success",
--                  "code"    : 200,
--                  "message" : "Pending KYC documents retrieved successfully.",
--                  "count"   : <number of documents>,
--                  "data"    : [ { kycDocId, vendorId, vendorName, userType,
--                                  documentNameId, documentName, documentUrl,
--                                  version, documentStatus, uploadedOn } ]
--                }
--                When no rows exist, "data" is [] and "count" is 0
--                (never NULL).
--
-- Tables Used:   dbo.Niv_Vendor_KYC_Documents  (documents)
--                dbo.Niv_Vendor               (vendor name)
--                dbo.Niv_KYC_Document_Master  (document name)
--
-- Change Log
-- ---------------------------------------------------------------------------
-- Date         Author            Description
-- ---------------------------------------------------------------------------
-- 2026-10-24 Venkata Ramana    Initial version.
-- 2026-10-24 Venkata Ramana      Replaced correlated subqueries with joins,
--                                standardized JSON response envelope and
--                                camelCase keys, removed NOLOCK, added
--                                deterministic ordering.
-- ---------------------------------------------------------------------------
-- =============================================
CREATE   FUNCTION [dbo].[fn_GetPendingVendorKYCDocuments]()
RETURNS NVARCHAR(MAX)
AS
BEGIN
    -- -------------------------------------------------------------------
    -- Variable declarations
    -- -------------------------------------------------------------------
    DECLARE @data     NVARCHAR(MAX);  -- JSON array of pending documents
    DECLARE @count    INT;            -- Number of documents returned
    DECLARE @response NVARCHAR(MAX);  -- Final JSON envelope
    -- -------------------------------------------------------------------
    -- Step 1: Build the JSON array of pending documents.
    --   * LEFT JOINs keep a document in the result even if the vendor or
    --     the document master record is missing or inactive.
    --   * The master join uses d.user_type (not a hard-coded 'G') so that
    --     other user types are matched correctly.
    --   * Keys are camelCase, the industry standard for JSON APIs.
    -- -------------------------------------------------------------------
    SET @data =
    (
        SELECT
            d.KYC_doc_id          AS kycDocId,
            d.vendorid            AS vendorId,
            v.[name]              AS vendorName,
            CASE d.user_type
                WHEN 'G' THEN 'Guard'
                ELSE d.user_type              -- unknown types are not lost
            END                   AS userType,
            d.document_name_id    AS documentNameId,
            m.document_name       AS documentName,
            CONVERT(varchar(max), DECRYPTBYPASSPHRASE('KTS', d.document_Url))        AS documentUrl,
            d.[version]           AS [version],
            CASE d.[status]
                WHEN 'P' THEN 'Document Pending'
                ELSE d.[status]
            END                   AS documentStatus,
            d.uploaded_on         AS uploadedOn   -- ISO 8601 in JSON
        FROM dbo.Niv_Vendor_KYC_Documents AS d
        LEFT JOIN dbo.Niv_Vendor AS v
            ON v.vendor_id = d.vendorid
        LEFT JOIN dbo.Niv_KYC_Document_Master AS m
            ON  m.document_name_id = d.document_name_id
            
            AND m.user_type        = d.user_type
            AND m.is_active        = 'A'
            and v.contract_status = 'P'
        WHERE d.[status] = 'P'
              and v.service_type = 'GUARD'
        ORDER BY
            d.uploaded_on DESC,
            d.KYC_doc_id  DESC            -- tie-breaker for stable order
        FOR JSON PATH, INCLUDE_NULL_VALUES
    );
    -- Return an empty array instead of NULL when there are no rows
    SET @data = ISNULL(@data, N'[]');
    -- -------------------------------------------------------------------
    -- Step 2: Count rows from the same JSON so count and data always match
    -- -------------------------------------------------------------------
    SELECT @count = COUNT(*)
    FROM OPENJSON(@data);
    -- -------------------------------------------------------------------
    -- Step 3: Wrap in the standard response envelope.
    --   JSON_QUERY prevents @data from being escaped as a string.
    -- -------------------------------------------------------------------
    SET @response =
    (
        SELECT
            N'success'                                        AS [status],
            200                                               AS [code],
            N'Pending KYC documents retrieved successfully.'  AS [message],
            @count                                            AS [count],
            JSON_QUERY(@data)                                 AS [data]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    RETURN @response;
END
GO
