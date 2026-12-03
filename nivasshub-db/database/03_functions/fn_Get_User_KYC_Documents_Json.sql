/****** Object:  UserDefinedFunction [dbo].[fn_Get_User_KYC_Documents_Json]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  2026-09-23
-- Modified by:  Venkata Ramana
-- Modified date: 2026-09-23
-- Description:  Retrieves KYC document details for a given UserId
--               from NIV_User_KYC_Documents, along with the associated
--               user name and document name, and returns the result
--               as a JSON array string.
--
-- Returns:      NVARCHAR(MAX) - JSON array of KYC document records.
--               Returns '[]' if no records are found for the UserId.
--
-- Change Log:
-- -----------------------------------------------------------------
-- Date         Author              Description
-- -----------------------------------------------------------------
-- 2026-09-23   Venkata Ramana      Initial version converted from
--                                  inline SELECT to a scalar function.
--                                  - Fixed unreachable duplicate
--                                    WHEN status = 'R' CASE branch.
--                                  - Fixed spelling: "verificatio"
--                                    -> "verification".
--                                  - Output normalized to JSON.
--                                  - Normalized indentation / naming
--                                    to camelCase for JSON fields.
-- -----------------------------------------------------------------
-- =============================================
CREATE   FUNCTION [dbo].[fn_Get_User_KYC_Documents_Json]
(
    @UserId INT
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    DECLARE @ResultJson NVARCHAR(MAX);
    SELECT @ResultJson =
    (
        SELECT
            d.KYC_doc_id,
            d.user_id,
            (
                SELECT u.name
                FROM Niv_Users u WITH (NOLOCK)
                WHERE u.id = d.user_id
            )                       AS userName,
            d.user_type             AS userType,
            d.document_name_id      AS documentNameId,
            (
                SELECT m.document_name
                FROM Niv_KYC_Document_Master m WITH (NOLOCK)
                WHERE m.document_name_id = d.document_name_id
                  AND m.is_active = 'A'
            )                       AS documentName,
            d.document_url          AS documentUrl,
            CASE d.status
                WHEN 'P' THEN 'Document is in pending state.'
                WHEN 'A' THEN 'Document Approved!'
                WHEN 'R' THEN 'Document Rejected.'
                WHEN 'I' THEN 'Document verification in-progress.'
                ELSE 'N/A'
            END                     AS documentStatus,
            CASE
                WHEN d.status = 'R' THEN d.reject_reason
                ELSE 'N/A'
            END                     AS rejectionReason,
            d.updated_on            AS updatedOn
        FROM NIV_User_KYC_Documents d WITH (NOLOCK)
        WHERE d.user_id = @UserId
        FOR JSON PATH
    );
    RETURN ISNULL(@ResultJson, '[]');
END
GO
