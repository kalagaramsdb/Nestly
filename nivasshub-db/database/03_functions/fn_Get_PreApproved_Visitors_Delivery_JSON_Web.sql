/****** Object:  UserDefinedFunction [dbo].[fn_Get_PreApproved_Visitors_Delivery_JSON_Web]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  2026-11-20
-- Modified:     
-- Modified:     
-- Description:  Returns all active pre-approved delivery visitors for a
--               given society. Each record contains the resident, the
--               delivery company, the delivery person and the expected
--               date and time of arrival.
--
--               Only records satisfying ALL of the following are returned:
--                 1. Resident is active          (Niv_Residents.is_active = 'A')
--                 2. Delivery company is active  (NIV_Food_Delivery_Companies_List.status = 'A')
--                 3. Resident belongs to the requested society (soc_id)
--
-- Parameters:   @societyId  BIGINT  - Society identifier (must be > 0)
--
-- Returns:      NVARCHAR(MAX) - JSON response envelope:
--               {
--                 "success"     : true | false,
--                 "statusCode"  : 200 | 400,
--                 "message"     : "<description>",
--                 "totalRecords": <int>,
--                 "data"        : [ { deliveryPreApprovedId, residentId,
--                                     residentName, deliveryCompanyId,
--                                     deliveryCompanyName, personName,
--                                     expectedDate, expectedTime } ]
--               }
--
-- Usage:        SELECT dbo.fn_Get_PreApproved_Visitors_Delivery_JSON(101);
--
-- Change Log
-- ---------------------------------------------------------------------
-- Date         Author            Description
-- ---------------------------------------------------------------------
-- 2026-11-20   Venkata Ramana    Initial version. Converted query to a
--                                scalar function returning JSON.
-- =============================================
CREATE   FUNCTION [dbo].[fn_Get_PreApproved_Visitors_Delivery_JSON_Web]
(
    @societyId BIGINT
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    -- -----------------------------------------------------------------
    -- Variable declarations
    -- -----------------------------------------------------------------
    DECLARE @data         NVARCHAR(MAX);   -- JSON array of delivery records
    DECLARE @totalRecords INT;             -- Number of records returned
    -- -----------------------------------------------------------------
    -- Input validation
    -- Reject NULL or non-positive society ids with a 400 (Bad Request)
    -- -----------------------------------------------------------------
    IF @societyId IS NULL OR @societyId <= 0
    BEGIN
        RETURN
        (
            SELECT
                CAST(0 AS BIT)                      AS success,
                400                                 AS statusCode,
                N'Invalid societyId.'               AS message,
                0                                   AS totalRecords,
                JSON_QUERY(N'[]')                   AS data
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END;
    -- -----------------------------------------------------------------
    -- Fetch pre-approved deliveries
    -- The CTE is used so that the data and the record count come from
    -- the same query definition.
    -- -----------------------------------------------------------------
    WITH preApprovedDeliveries AS
    (
        SELECT
            pd.delivery_preapproved_id   AS deliveryPreApprovedId,
            pd.resident_id               AS residentId,
            u.name                       AS residentName,
            pd.delivery_company          AS deliveryCompanyId,
            fd.delivry_company_name      AS deliveryCompanyName,  -- Physical column name is misspelt in the table; alias corrected
            pd.person_name               AS personName,
            pd.expected_date             AS expectedDate,
            pd.expected_time             AS expectedTime
        FROM dbo.Niv_Operations_Visitors_Pre_Approvals_Delivery AS pd WITH (NOLOCK)
        INNER JOIN dbo.Niv_Residents AS r WITH (NOLOCK)
            ON  r.residents_id = pd.resident_id
        INNER JOIN dbo.Niv_Users AS u WITH (NOLOCK)
            ON  u.id = r.user_id
        INNER JOIN dbo.NIV_Food_Delivery_Companies_List AS fd WITH (NOLOCK)
            ON  fd.food_delivery_company_id = pd.delivery_company
        WHERE fd.status    = 'A'          -- Active delivery company
          AND r.is_active  = 'A'          -- Active resident
          AND r.soc_id     = @societyId   -- Requested society
    )
    SELECT
        @data = (
                    SELECT
                        pad.deliveryPreApprovedId,
                        pad.residentId,
                        pad.residentName,
                        pad.deliveryCompanyId,
                        pad.deliveryCompanyName,
                        pad.personName,
                        pad.expectedDate,
                        pad.expectedTime
                    FROM preApprovedDeliveries AS pad
                    ORDER BY
                        pad.expectedDate ASC,     -- Earliest date first
                        pad.expectedTime ASC      -- Earliest time first
                    FOR JSON PATH, INCLUDE_NULL_VALUES
                ),
        @totalRecords = (
                    SELECT COUNT(*)
                    FROM preApprovedDeliveries
                );
    -- -----------------------------------------------------------------
    -- Build and return the standard response envelope
    -- JSON_QUERY prevents the data array from being escaped as a string
    -- -----------------------------------------------------------------
    RETURN
    (
        SELECT
            CAST(1 AS BIT)                              AS success,
            200                                         AS statusCode,
            CASE
                WHEN @totalRecords > 0
                    THEN N'Pre-approved deliveries fetched successfully.'
                ELSE N'No pre-approved deliveries found.'
            END                                         AS message,
            @totalRecords                               AS totalRecords,
            JSON_QUERY(ISNULL(@data, N'[]'))            AS data
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
END
GO
