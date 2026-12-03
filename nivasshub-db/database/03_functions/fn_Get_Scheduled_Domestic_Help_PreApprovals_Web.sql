/****** Object:  UserDefinedFunction [dbo].[fn_Get_Scheduled_Domestic_Help_PreApprovals_Web]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  2026-11-26
-- Modified:     
-- Modified:     
-- Description:  Returns all domestic-help pre-approvals in 'Scheduled' (status = 'S')
--               state for the given society. Each record is enriched with the
--               domestic-help company details (name, icon) and the resident's name.
--               Replaces three separate queries with one set-based query.
--
-- Parameters:   @SocietyId INT - Society identifier (Niv_Residents.soc_id)
--
-- Returns:      NVARCHAR(MAX) - JSON document:
--               {
--                 "status"    : "success",
--                 "societyId" : 33,
--                 "count"     : 1,
--                 "data"      : [
--                   {
--                     "preApprovalId"  : 1,
--                     "residentId"     : 100,
--                     "residentName"   : "John Doe",
--                     "companyId"      : 5,
--                     "companyName"    : "ABC Services",
--                     "companyIcon"    : "icon.png",
--                     "personName"     : "Ramesh",
--                     "expectedDate"   : "2026-11-30",   -- ISO 8601 (yyyy-MM-dd)
--                     "expectedTime"   : "09:30:00"      -- ISO 8601 (HH:mm:ss)
--                   }
--                 ]
--               }
--
-- Change log:
--   2026-11-26  Venkata Ramana  Initial version.
--                               - Merged 3 queries into one set-based query.
--                               - Replaced hard-coded resident (100) and society (33)
--                                 with the @SocietyId parameter.
--                               - Replaced comma joins with explicit JOIN syntax.
--                               - Applied NOLOCK hint to every table.
--                               - JSON output with camelCase keys and ISO 8601 dates.
-- =============================================
CREATE   FUNCTION [dbo].[fn_Get_Scheduled_Domestic_Help_PreApprovals_Web]
(
    @SocietyId INT
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    RETURN
    (
        SELECT
            N'success'                                   AS [status],
            @SocietyId                                   AS [societyId],
            (
                SELECT COUNT(1)
                FROM   dbo.Niv_Operations_Visitors_Pre_Approvals_Domestic_Help AS pa WITH (NOLOCK)
                INNER JOIN dbo.Niv_Residents                                   AS r  WITH (NOLOCK)
                        ON r.residents_id = pa.resident_id
                WHERE  pa.status   = 'S'                 -- S = Scheduled
                  AND  r.soc_id    = @SocietyId
                  AND  r.is_active = 'A'
            )                                            AS [count],
            JSON_QUERY
            (
                ISNULL
                (
                    (
                        SELECT
                            pa.domestic_help_preapproved_id                AS [preApprovalId],
                            pa.resident_id                                 AS [residentId],
                            u.name                                         AS [residentName],
                            c.Domestic_Help_Company_ID                     AS [companyId],
                            c.Company_Name                                 AS [companyName],
                            c.icon_image                                   AS [companyIcon],
                            pa.person_name                                 AS [personName],
                            CONVERT(VARCHAR(10), pa.expected_date, 23)     AS [expectedDate],  -- yyyy-MM-dd
                            CONVERT(VARCHAR(8),  pa.expected_time, 108)    AS [expectedTime]   -- HH:mm:ss
                        FROM       dbo.Niv_Operations_Visitors_Pre_Approvals_Domestic_Help AS pa WITH (NOLOCK)
                        INNER JOIN dbo.Niv_Residents                                       AS r  WITH (NOLOCK)
                                ON r.residents_id = pa.resident_id
                               AND r.soc_id       = @SocietyId
                               AND r.is_active    = 'A'
                        INNER JOIN dbo.Niv_Users                                           AS u  WITH (NOLOCK)
                                ON u.id           = r.user_id
                               AND u.soc_id       = r.soc_id
                               AND u.isactive     = 'A'
                        LEFT JOIN  dbo.NIV_Domestic_Help_Company                           AS c  WITH (NOLOCK)
                                ON c.Domestic_Help_Company_ID = pa.domestic_help_company
                               AND c.status       = 'A'
                        WHERE      pa.status      = 'S'  -- S = Scheduled
                        ORDER BY   pa.expected_date, pa.expected_time
                        FOR JSON PATH, INCLUDE_NULL_VALUES
                    ),
                    N'[]'                                -- Empty array when no rows found
                )
            )                                            AS [data]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
END
GO
