/****** Object:  UserDefinedFunction [dbo].[fn_GetSocietyKYCDocuments_JSON]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE FUNCTION [dbo].[fn_GetSocietyKYCDocuments_JSON]
(
    @SocId INT
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    DECLARE @Result NVARCHAR(MAX);
    -- Step 1: applicable documents for this society (India => 'IN' + 'ALL', otherwise 'ALL'),
    -- joined to the society's latest submission for each document (if any)
    DECLARE @Docs TABLE
    (
        document_name_id INT,
        document_name    VARCHAR(200),
        description      VARCHAR(MAX),
        is_mandatory     CHAR(1),
        document_url     VARCHAR(MAX),
        uploaded_on      DATETIME,
        status           CHAR(1),
        reject_reason    VARCHAR(MAX)
    );
    INSERT INTO @Docs
    SELECT  m.document_name_id,
            m.document_name,
            CAST(m.description AS VARCHAR(MAX)),
            m.is_mandatory,
            d.document_url,
            d.uploaded_on,
            ISNULL(d.status, 'N'),                 -- no submission = Not Uploaded
            CAST(d.reject_reason AS VARCHAR(MAX))
    FROM    Niv_KYC_Document_Master AS m WITH (NOLOCK)
    OUTER APPLY (
        SELECT TOP 1 x.document_url, x.uploaded_on, x.status, x.reject_reason
        FROM   NIV_Society_KYC_Documents AS x WITH (NOLOCK)
        WHERE  x.soc_id           = @SocId
          AND  x.document_name_id = m.document_name_id
        ORDER BY x.uploaded_on DESC                -- latest submission only
    ) AS d
    WHERE   m.user_type = 'S'
      AND   m.kyc_for   = 'S'
      AND   m.is_active = 'A'
      AND   (
                m.country_code = 'ALL'
                OR (
                    m.country_code = 'IN'
                    AND EXISTS (
                        SELECT 1
                        FROM   Niv_Society_Registrations AS r WITH (NOLOCK)
                        WHERE  r.soc_id   = @SocId
                          AND  r.isactive = 'P'
                          AND  r.country  = 'India'
                    )
                )
            );
    -- Step 2: build the JSON from that single set
    SELECT @Result = (
        SELECT
            -- SECTION 1: Required_Documents
            (
                SELECT
                    ISNULL(CAST(SUM(CASE WHEN is_mandatory = 'Y' THEN 1 ELSE 0 END) AS VARCHAR(10)), '0')
                    + ' (Required) + ' +
                    ISNULL(CAST(SUM(CASE WHEN is_mandatory <> 'Y' THEN 1 ELSE 0 END) AS VARCHAR(10)), '0')
                    + ' (Optional)'
                FROM @Docs
            ) AS Required_Documents,
            -- SECTION 2: Documents
            JSON_QUERY(ISNULL((
                SELECT
                    document_name_id AS Document_id,
                    document_name    AS Document_Name,
                    description      AS Description,
                    CASE WHEN is_mandatory = 'Y'
                         THEN 'Mandatory Document'
                         ELSE 'Not Mandatory'
                    END              AS Document_Type,
                    CASE WHEN ISNULL(document_url, '') <> '' AND status <> 'N'
                         THEN 'Yes' ELSE 'No'
                    END              AS Document_Uploaded_Or_not,
                    CASE WHEN ISNULL(document_url, '') <> '' AND status <> 'N'
                         THEN document_url
                    END              AS Document_Path,
                    CASE WHEN ISNULL(document_url, '') <> '' AND status <> 'N'
                         THEN CONCAT(document_url, '. uploaded ', CONVERT(VARCHAR(10), uploaded_on, 103))
                    END              AS Document_Details,
                    CASE status
                        WHEN 'N' THEN 'Not Uploaded'
                        WHEN 'A' THEN 'Approved'
                        WHEN 'R' THEN 'Rejected'
                        WHEN 'P' THEN 'Verification Pending'
                        WHEN 'I' THEN 'Verification In Progress'
                        ELSE 'Unknown'
                    END              AS KYC_Status,
                    CASE WHEN reject_reason = 'N.A.' THEN '' ELSE reject_reason END AS Rejection_Reason
                FROM @Docs
                ORDER BY document_name_id
                FOR JSON PATH, INCLUDE_NULL_VALUES
            ), '[]')) AS Documents,
            -- SECTION 3: Status_Summary
            JSON_QUERY((
                SELECT
                    ISNULL(SUM(CASE WHEN status = 'A'         THEN 1 ELSE 0 END), 0) AS Verified,
                    ISNULL(SUM(CASE WHEN status IN ('P','I')  THEN 1 ELSE 0 END), 0) AS Awaiting_Review,
                    ISNULL(SUM(CASE WHEN status IN ('N','R')  THEN 1 ELSE 0 END), 0) AS Needs_Attention
                FROM @Docs
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            )) AS Status_Summary
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    RETURN @Result;
END
GO
