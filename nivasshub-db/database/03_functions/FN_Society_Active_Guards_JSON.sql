/****** Object:  UserDefinedFunction [dbo].[FN_Society_Active_Guards_JSON]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  17-Nov-2026
-- Modified by:  
-- Modified on:  
-- Description:  Returns active societies together with their active vendors
--               and the active security guards of each vendor, as a single
--               JSON response envelope.
--
--               Access rules:
--                 * @AdminId = 21 (super admin) : all active societies.
--                 * Any other @AdminId          : only the society passed in @SocId.
--
--               Data sources:
--                 * dbo.Niv_Society_Registrations : society master (name is encrypted)
--                 * dbo.Niv_Vendor                : vendor contracts (phone is encrypted)
--                 * dbo.Niv_Staff_Details         : staff (staff_type 'G' = Security Guard)
--
-- Parameters:   @AdminId INT : Id of the logged-in admin. 21 = super admin.
--               @SocId   INT : Society id. Required for every admin except 21.
--                              Change the data type to match
--                              Niv_Society_Registrations.soc_id if it is not INT.
--
-- Returns:      Single-row, single-column table (ResponseJson, NVARCHAR(MAX)).
--               Envelope: { status, code, message, data[], meta }
--                 200 = success, 400 = invalid input, 404 = no active society found.
--               data[] = society -> vendors[] -> staffDetails[]
--
-- Usage:        SELECT ResponseJson FROM dbo.FN_Society_Active_Guards_JSON(21, NULL);
--               SELECT ResponseJson FROM dbo.FN_Society_Active_Guards_JSON(5, 102);
--
-- Requires:     SQL Server 2016 SP1 or later (FOR JSON, OPENJSON, CREATE OR ALTER).
--
-- Change log
-- ---------------------------------------------------------------------------
-- Date         | Author          | Ticket | Description
-- ---------------------------------------------------------------------------
-- 17-Nov-2026  | Venkata Ramana  |        | Initial version.
-- 
-- 
-- ---------------------------------------------------------------------------
-- =============================================
CREATE   FUNCTION [dbo].[FN_Society_Active_Guards_JSON]
(
    @AdminId INT,
    @SocId   INT = NULL
)
RETURNS TABLE
AS
RETURN
(
    SELECT
        (
            -- ---------------------------------------------------------
            -- Response envelope (single JSON object)
            -- ---------------------------------------------------------
            SELECT
                CASE rc.ResponseCode
                    WHEN 200 THEN 'success'
                    ELSE 'error'
                END                                         AS [status],
                rc.ResponseCode                             AS [code],
                CASE rc.ResponseCode
                    WHEN 200 THEN 'Societies retrieved successfully.'
                    WHEN 404 THEN 'No active society found.'
                    ELSE 'Invalid input: AdminId is required, and SocId is required for non-super admins.'
                END                                         AS [message],
                JSON_QUERY(pl.SocietiesJson)                AS [data],          -- JSON_QUERY prevents the array being escaped as a string
                pl.SocietyCount                             AS [meta.totalSocieties],
                SYSUTCDATETIME()                            AS [meta.generatedAtUtc]
            FROM
            (
                -- -----------------------------------------------------
                -- Payload: society -> vendors -> staffDetails
                -- -----------------------------------------------------
                SELECT
                    sj.SocietiesJson,
                    (SELECT COUNT(*) FROM OPENJSON(sj.SocietiesJson)) AS SocietyCount
                FROM
                (
                    SELECT
                        ISNULL
                        (
                            (
                                SELECT
                                    soc.soc_id                                                      AS socId,
                                    CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE('KTS', soc.society_name))
                                                                                                    AS societyName,
                                    -- Vendors of the society (empty array when none)
                                    JSON_QUERY
                                    (
                                        ISNULL
                                        (
                                            (
                                                SELECT
                                                    ven.vendor_id                                   AS vendorId,
                                                    ven.name                                        AS vendorName,
                                                    ven.service_type                                AS serviceType,
                                                    ven.contract_start                              AS contractStartDate,
                                                    ven.contract_end                                AS contractEndDate,
                                                    ISNULL(ven.cont_code + ' - ', '')
                                                        + CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE('KTS', ven.phone))
                                                                                                    AS mobileNumber,
                                                    -- Active security guards of the vendor (empty array when none)
                                                    JSON_QUERY
                                                    (
                                                        ISNULL
                                                        (
                                                            (
                                                                SELECT
                                                                    stf.employee_code               AS employeeCode,
                                                                    stf.joining_date                AS joiningDate,
                                                                    'Security Guard'                AS staffType
                                                                FROM dbo.Niv_Staff_Details AS stf WITH (NOLOCK)
                                                                WHERE stf.vendor_id  = ven.vendor_id
                                                                  AND stf.soc_id     = soc.soc_id
                                                                  AND stf.status     = 'A'          -- active staff only
                                                                  AND stf.staff_type = 'G'          -- G = Security Guard
                                                                ORDER BY stf.employee_code
                                                                FOR JSON PATH
                                                            ),
                                                            '[]'
                                                        )
                                                    )                                               AS staffDetails
                                                FROM dbo.Niv_Vendor AS ven WITH (NOLOCK)
                                                WHERE ven.society_id      = soc.soc_id
                                                  AND ven.contract_status = 'A'                     -- active contracts only
                                                ORDER BY ven.vendor_id
                                                FOR JSON PATH
                                            ),
                                            '[]'
                                        )
                                    )                                                               AS vendors
                                FROM dbo.Niv_Society_Registrations AS soc WITH (NOLOCK)
                                WHERE soc.isactive = 'A'                                            -- active societies only
                                  AND @AdminId IS NOT NULL                                          -- guard against NULL admin
                                  AND (
                                          @AdminId = 21                                             -- super admin: all societies
                                          OR soc.soc_id = @SocId                                    -- others: requested society only
                                      )
                                ORDER BY soc.soc_id
                                FOR JSON PATH
                            ),
                            '[]'                                                                    -- no rows -> empty array, never NULL
                        ) AS SocietiesJson
                ) AS sj
            ) AS pl
            -- Derive the response code once and reuse it above
            CROSS APPLY
            (
                SELECT
                    CASE
                        WHEN @AdminId IS NULL
                          OR (@AdminId <> 21 AND @SocId IS NULL) THEN 400
                        WHEN pl.SocietyCount > 0                 THEN 200
                        ELSE 404
                    END AS ResponseCode
            ) AS rc
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        ) AS ResponseJson
);
GO
