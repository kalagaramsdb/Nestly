/****** Object:  UserDefinedFunction [dbo].[fn_Get_PreApproved_Visitors_Cabs_Web_JSON]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created By:   Venkata Ramana
-- Create Date:  2026-11-20
-- Modified By:  Venkata Ramana
-- Modified On:  2026-11-20
-- Description:  Returns all pending ('S' = Submitted) pre-approved cab
--               visitor requests for a given society, as a standard
--               JSON response envelope. Each record includes the cab
--               company name.
--
--               Data flow:
--                 Niv_Operations_Visitors_Pre_Approvals_Cab (pc)
--                   -> Niv_Residents (r)   : resident -> society mapping
--                   -> Niv_Users (u)       : resident must be a valid user
--                   -> NIV_Cab_Company (cc): cab company name (active only,
--                                            LEFT JOIN so requests are not
--                                            lost if the company is inactive
--                                            or missing)
--
--               Sort order: expected_date ASC, then expected_time DESC
--               (preserved from the original query).
--
-- Parameters:
--   @society_id  BIGINT  - Society identifier (Niv_Residents.soc_id).
--                          Must be a positive, non-NULL value.
--
-- Returns:      NVARCHAR(MAX) - JSON object:
--               {
--                 "success"       : true | false,
--                 "statusCode"    : 200 | 400,
--                 "message"       : "<human readable message>",
--                 "totalRecords"  : <int>,
--                 "data"          : [ { cabPreApprovedId, residentId,
--                                       cabCompanyId, cabCompanyName,
--                                       vehicleNumber, recurringDays,
--                                       validityType, expectedDate,
--                                       expectedTime } ],
--                 "timestampUtc"  : "<ISO-8601 UTC datetime>"
--               }
--
-- Usage:        SELECT dbo.fn_Get_PreApproved_Visitors_Cabs_JSON(101);
--
-- Change Log
-- ---------------------------------------------------------------------
-- Date        | Modified By    | Description
-- ---------------------------------------------------------------------
-- 2026-11-20  | Venkata Ramana | Initial version. Converted ad hoc query
--             |                | into a function with JSON output.
-- 2026-11-20  | Venkata Ramana | Added cabCompanyName (after cabCompanyId)
--             |                | from NIV_Cab_Company (status = 'A').
-- =============================================
CREATE   FUNCTION [dbo].[fn_Get_PreApproved_Visitors_Cabs_Web_JSON]
(
    @society_id BIGINT
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    /* -----------------------------------------------------------------
       Variable declarations
       ----------------------------------------------------------------- */
    DECLARE @status_submitted CHAR(1)       = 'S';      -- Status code: Submitted
    DECLARE @status_active    CHAR(1)       = 'A';      -- Status code: Active
    DECLARE @data             NVARCHAR(MAX);            -- JSON array of records
    DECLARE @total_records    INT           = 0;        -- Number of records returned
    DECLARE @message          NVARCHAR(200);            -- Response message
    DECLARE @status_code      INT;                      -- HTTP-style status code
    DECLARE @is_success       BIT;                      -- Success flag
    /* -----------------------------------------------------------------
       Step 1: Validate input
       ----------------------------------------------------------------- */
    IF @society_id IS NULL OR @society_id <= 0
    BEGIN
        SET @is_success  = 0;
        SET @status_code = 400;
        SET @message     = N'Invalid society_id. A positive value is required.';
        SET @data        = N'[]';
    END
    ELSE
    BEGIN
        /* -------------------------------------------------------------
           Step 2: Fetch pending cab pre-approvals as a JSON array
           ------------------------------------------------------------- */
        SET @data =
        (
            SELECT
                pc.cab_preapproved_id   AS cabPreApprovedId,
                pc.resident_id          AS residentId,
                pc.cab_company_id       AS cabCompanyId,
                cc.company_name         AS cabCompanyName,
                pc.vehicle_number       AS vehicleNumber,
                pc.recurring_days       AS recurringDays,
                pc.validity_type        AS validityType,
                pc.expected_date        AS expectedDate,
                pc.expected_time        AS expectedTime
            FROM dbo.Niv_Operations_Visitors_Pre_Approvals_Cab AS pc WITH (NOLOCK)
            INNER JOIN dbo.Niv_Residents AS r WITH (NOLOCK)
                ON  r.residents_id = pc.resident_id
            INNER JOIN dbo.Niv_Users AS u WITH (NOLOCK)
                ON  u.id = r.user_id
            LEFT JOIN dbo.NIV_Cab_Company AS cc WITH (NOLOCK)
                ON  cc.cab_company_id = pc.cab_company_id
                AND cc.status         = @status_active
            WHERE r.soc_id   = @society_id
              AND pc.status  = @status_submitted
            ORDER BY
                pc.expected_date ASC,
                pc.expected_time DESC
            FOR JSON PATH, INCLUDE_NULL_VALUES
        );
        /* Return an empty array (not NULL) when no rows match */
        SET @data = ISNULL(@data, N'[]');
        /* -------------------------------------------------------------
           Step 3: Build response metadata
           ------------------------------------------------------------- */
        SELECT @total_records = COUNT(*)
        FROM OPENJSON(@data);
        SET @is_success  = 1;
        SET @status_code = 200;
        SET @message     = CASE
                               WHEN @total_records > 0
                                   THEN N'Pre-approved cab visitors retrieved successfully.'
                               ELSE N'No pre-approved cab visitors found.'
                           END;
    END
    /* -----------------------------------------------------------------
       Step 4: Wrap everything in the standard response envelope
       ----------------------------------------------------------------- */
    RETURN
    (
        SELECT
            @is_success                 AS success,
            @status_code                AS statusCode,
            @message                    AS message,
            @total_records              AS totalRecords,
            JSON_QUERY(@data)           AS data,        -- embeds array as JSON, not escaped text
            SYSUTCDATETIME()            AS timestampUtc
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
END
GO
