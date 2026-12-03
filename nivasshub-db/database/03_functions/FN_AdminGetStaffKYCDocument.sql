/****** Object:  UserDefinedFunction [dbo].[FN_AdminGetStaffKYCDocument]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:        Venkata Ramana
-- Created By:    Venkata Ramana
-- Create Date:   2026-11-01
-- Modified By:   Venkata Ramana
-- Modified Date: 2026-11-27
-- Description:   Returns all staff (non-guard) vendor KYC documents that are
--                still pending review (status = 'P'), newest upload first, as
--                a JSON envelope consumed by USP_Admin_Staff_KYC_Documents_GET.
--
-- Parameters:    None
--
-- Returns:       NVARCHAR(MAX) - JSON object:
--                {
--                  "statusCode"   : 200,
--                  "message"      : "Staff KYC documents retrieved successfully.",
--                  "totalRecords" : <number of documents>,
--                  "data"         : [ { kycDocId, vendorId, vendorName, userType,
--                                       documentNameId, documentName, documentUrl,
--                                       version, documentStatus, uploadedOn } ]
--                }
--                When no rows exist, "data" is [] and "totalRecords" is 0
--                (never NULL).
--
-- Tables Used:   dbo.Niv_Vendor_KYC_Documents  (documents)
--                dbo.Niv_Vendor               (vendor name, service type)
--                dbo.Niv_KYC_Document_Master  (document name)
--
-- Used By:       dbo.USP_Admin_Staff_KYC_Documents_GET
--                (reads $.statusCode, $.message, $.totalRecords, $.data)
--
-- Change Log
-- ---------------------------------------------------------------------------
-- Date         Author            Description
-- ---------------------------------------------------------------------------
-- 2026-11-01   Venkata Ramana    Initial version (copied from
--                                fn_GetPendingVendorKYCDocuments).
-- 2026-11-27   Venkata Ramana    Envelope keys changed to statusCode / message /
--                                totalRecords / data to match the stored
--                                procedure (fixes "no status code" error 50002).
--                                service_type and status filters moved to
--                                WHERE; contract_status removed from the join
--                                so documentName is filled for all rows.
--                                NULL service_type rows are kept.
--                                Header updated.
-- ---------------------------------------------------------------------------
-- =============================================
CREATE FUNCTION [dbo].[FN_AdminGetStaffKYCDocument]()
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
    -- Step 1: Build the JSON array of pending staff documents.
    --   * INNER JOIN on Niv_Vendor because the service_type filter needs it.
    --   * LEFT JOIN on the master keeps a document even when its master
    --     record is missing or inactive (documentName is then null).
    --   * All row filters live in WHERE; a condition in a LEFT JOIN's ON
    --     clause never removes rows.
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
            CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE('KTS', d.document_Url)) AS documentUrl,
            d.[version]           AS [version],
            CASE d.[status]
                WHEN 'P' THEN 'Document Pending'
                ELSE d.[status]
            END                   AS documentStatus,
            d.uploaded_on         AS uploadedOn   -- ISO 8601 in JSON
        FROM dbo.Niv_Vendor_KYC_Documents AS d
        INNER JOIN dbo.Niv_Vendor AS v
            ON v.vendor_id = d.vendorid
        LEFT JOIN dbo.Niv_KYC_Document_Master AS m
            ON  m.document_name_id = d.document_name_id
            AND m.user_type        = d.user_type
            AND m.is_active        = 'A'
        WHERE d.[status] = 'P'
          AND ISNULL(v.service_type, '') <> 'GUARD'   -- staff only; keeps NULL service_type
          -- AND v.contract_status = 'P'              -- enable only if pending contracts are required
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
    -- Step 3: Wrap in the envelope the stored procedure expects.
    --   JSON_QUERY prevents @data from being escaped as a string.
    -- -------------------------------------------------------------------
    SET @response =
    (
        SELECT
            200                                               AS [statusCode],
            N'Staff KYC documents retrieved successfully.'    AS [message],
            @count                                            AS [totalRecords],
            JSON_QUERY(@data)                                 AS [data]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    RETURN @response;
END
GO
