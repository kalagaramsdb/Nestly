/****** Object:  UserDefinedFunction [dbo].[fn_Get_PreApproved_Visitors_Web_JSON]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  2026-11-19
-- Modified by:
-- Modified date:
-- Description:  Returns the pre-approved visitors (status = 'S') of a society
--               as a standard JSON response envelope. Visitor mobile numbers
--               are masked (first 3 and last 3 digits are visible) so that
--               the full number is never exposed to the caller.
--
-- Parameters:   @SocietyId INT - Society identifier (Niv_Residents.soc_id).
--                                Must be a positive integer.
--
-- Returns:      NVARCHAR(MAX) - JSON object in the following format:
--               {
--                 "status"    : "success" | "error",
--                 "code"      : 200 | 400,
--                 "message"   : "<human readable message>",
--                 "data"      : {
--                                 "society_id" : <int>,
--                                 "total_count": <int>,
--                                 "visitors"   : [ { ... } ]
--                               } | null,
--                 "timestamp" : "<UTC time, ISO 8601>"
--               }
--
-- Usage:        SELECT dbo.fn_Get_PreApproved_Visitors_JSON(101) AS response;
--
-- Change log
-- ---------------------------------------------------------------------------
-- Date         Author           Description
-- ---------------------------------------------------------------------------
-- 2026-11-19   Venkata Ramana   Initial version (converted from ad-hoc query).
-- =============================================
CREATE   FUNCTION [dbo].[fn_Get_PreApproved_Visitors_Web_JSON]
(
    @SocietyId INT                      -- Match the data type of Niv_Residents.soc_id
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    -- -----------------------------------------------------------------
    -- Variable declarations
    -- -----------------------------------------------------------------
    DECLARE @Visitors      NVARCHAR(MAX);       -- JSON array of visitors
    DECLARE @TotalCount    INT;                 -- Number of visitors returned
    DECLARE @Response      NVARCHAR(MAX);       -- Final JSON response
    DECLARE @StatusCode    CHAR(1) = 'S';       -- Pre-approval status filter (as per original business rule)
    DECLARE @MaskThreshold INT     = 7;         -- Minimum mobile length that can be partially masked (3 + 3 visible + 1 hidden)
    -- -----------------------------------------------------------------
    -- Step 1: Validate input
    -- Scalar functions cannot use TRY...CATCH, so validate explicitly
    -- and return an error envelope instead of failing.
    -- -----------------------------------------------------------------
    IF @SocietyId IS NULL OR @SocietyId <= 0
    BEGIN
        SET @Response =
        (
            SELECT
                'error'                                                  AS [status],
                400                                                      AS [code],
                'Invalid society id. A positive integer is required.'    AS [message],
                NULL                                                     AS [data],
                CONVERT(VARCHAR(30), SYSUTCDATETIME(), 126) + 'Z'        AS [timestamp]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
        RETURN @Response;
    END;
    -- -----------------------------------------------------------------
    -- Step 2: Fetch pre-approved visitors as a JSON array
    -- INCLUDE_NULL_VALUES keeps the schema consistent for every record
    -- (for example, recurring_days is returned as null, not omitted).
    -- -----------------------------------------------------------------
    SET @Visitors =
    (
        SELECT
            pa.visitor_preapproved_id                                   AS visitor_preapproved_id,
            pa.resident_id                                              AS resident_id,
            pa.visitor_name                                             AS visitor_name,
            -- Mask the mobile number: "<country code> - 987****321".
            -- Short numbers are fully masked, otherwise LEFT and RIGHT
            -- would overlap and expose the complete number.
            -- CONCAT_WS skips NULL parts, so a missing country code
            -- does not produce a leading " - ".
            CONCAT_WS(
                ' - ',
                pa.visitor_mobile_country_code,
                CASE
                    WHEN LEN(pa.visitor_mobile) >= @MaskThreshold
                        THEN CONCAT(LEFT(pa.visitor_mobile, 3), '****', RIGHT(pa.visitor_mobile, 3))
                    ELSE REPLICATE('*', LEN(pa.visitor_mobile))
                END
            )                                                           AS visitor_mobile_number,
            -- Translate the validity type code into a readable guest type
            CASE pa.validity_type
                WHEN 'QI' THEN 'Quick Invite'
                WHEN 'FI' THEN 'Frequent Invite'
                WHEN 'PI' THEN 'Party Invite'
                ELSE 'Unknown'                                          -- Avoid NULL for unmapped codes
            END                                                         AS guest_type,
            pa.recurring_days                                           AS recurring_days,
            -- Dates and times are returned in ISO 8601 format
            CONVERT(VARCHAR(10), pa.expected_date, 23)                  AS expected_date,   -- yyyy-MM-dd
            CONVERT(VARCHAR(8),  pa.expected_time, 108)                 AS expected_time    -- HH:mm:ss
        FROM dbo.Niv_Operations_Visitors_Pre_Approvals AS pa WITH (NOLOCK)
        INNER JOIN dbo.Niv_Residents AS r WITH (NOLOCK)
            ON r.residents_id = pa.resident_id
        INNER JOIN dbo.Niv_Users AS u WITH (NOLOCK)             -- Ensures the resident has a valid user
            ON u.id = r.user_id
        WHERE pa.status = @StatusCode
          AND r.soc_id  = @SocietyId
        ORDER BY
            pa.expected_date DESC,                              -- Latest date first
            pa.expected_time DESC                               -- Then latest time first
        FOR JSON PATH, INCLUDE_NULL_VALUES
    );
    -- FOR JSON returns NULL when no rows qualify, so default to an empty array
    SET @Visitors = ISNULL(@Visitors, '[]');
    -- -----------------------------------------------------------------
    -- Step 3: Count the records in the JSON array
    -- -----------------------------------------------------------------
    SELECT @TotalCount = COUNT(*)
    FROM OPENJSON(@Visitors);
    -- -----------------------------------------------------------------
    -- Step 4: Build the standard response envelope
    -- JSON_QUERY prevents the visitors array from being escaped as a
    -- string inside the envelope.
    -- -----------------------------------------------------------------
    SET @Response =
    (
        SELECT
            'success'                                                AS [status],
            200                                                      AS [code],
            CASE
                WHEN @TotalCount = 0 THEN 'No pre-approved visitors found.'
                ELSE 'Pre-approved visitors retrieved successfully.'
            END                                                      AS [message],
            @SocietyId                                               AS [data.society_id],
            @TotalCount                                              AS [data.total_count],
            JSON_QUERY(@Visitors)                                    AS [data.visitors],
            CONVERT(VARCHAR(30), SYSUTCDATETIME(), 126) + 'Z'        AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    RETURN @Response;
END;
GO
