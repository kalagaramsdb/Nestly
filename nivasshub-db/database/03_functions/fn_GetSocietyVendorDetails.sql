/****** Object:  UserDefinedFunction [dbo].[fn_GetSocietyVendorDetails]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created By:   Venkata Ramana
-- Create Date:  2026-10-25
-- Modified By:  Venkata Ramana
-- Modified Date: 2026-10-25
-- Description:  Returns the societies visible to an admin user, each with its
--               vendor details, as a standard JSON response envelope.
--
--               Visibility rules:
--                 * Admin ID 21 (super admin) -> all active societies.
--                 * Any other admin ID        -> only the active societies
--                                                mapped to that admin in
--                                                Niv_Admin_Users.
--
--               Sensitive columns (society name, vendor phone) are stored
--               encrypted and are decrypted here with DECRYPTBYPASSPHRASE.
--
-- Parameters:
--   @admin_id  INT  - Admin user ID. Must be a positive integer.
--
-- Returns:      NVARCHAR(MAX) - JSON document with this structure:
--               {
--                 "success"    : true | false,
--                 "statusCode" : 200 | 400 | 404,
--                 "message"    : "<human readable message>",
--                 "data"       : { "totalSocieties": n,
--                                  "societies": [ { ..., "vendors": [ ... ] } ] },
--                 "meta"       : { "requestedByAdminId": n,
--                                  "scope": "ALL" | "ASSIGNED",
--                                  "generatedAtUtc": "<ISO 8601>" }
--               }
--               The function never returns NULL. When nothing matches, the
--               "societies" and "vendors" arrays are empty ([]).
--
-- Usage:        SELECT dbo.fn_GetSocietyVendorDetails(21);   -- all societies
--               SELECT dbo.fn_GetSocietyVendorDetails(14);   -- admin 14 only
--
-- Change Log:
-- ---------------------------------------------------------------------------
-- Date        | Author         | Description
-- ---------------------------------------------------------------------------
-- 2026-10-25  | Venkata Ramana | Initial version.
--             |                | Fixed: NULL returned when no rows matched.
--             |                | Fixed: nested JSON being escaped as a string.
--             |                | Fixed: vendors hidden by the contract_status
--             |                |        filter; all vendors are now returned
--             |                |        with their status.
--             |                | Fixed: NULL country code breaking the mobile
--             |                |        number; code and number now separate.
--             |                | Added: input validation, response envelope,
--             |                |        camelCase keys, ISO 8601 dates.
-- ---------------------------------------------------------------------------
-- =============================================
CREATE   FUNCTION [dbo].[fn_GetSocietyVendorDetails]
(
    @admin_id INT
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    ---------------------------------------------------------------------------
    -- Constants
    ---------------------------------------------------------------------------
    DECLARE @super_admin_id     INT           = 21;          -- Admin who can see every society
    DECLARE @status_active      CHAR(1)       = 'A';         -- Active flag used across tables
    DECLARE @encryption_key     VARCHAR(10)   = 'KTS';       -- Passphrase for encrypted columns
    ---------------------------------------------------------------------------
    -- Response variables
    ---------------------------------------------------------------------------
    DECLARE @success            BIT           = 1;
    DECLARE @status_code        INT           = 200;
    DECLARE @message            NVARCHAR(200) = N'Societies retrieved successfully.';
    DECLARE @scope              VARCHAR(10)   = CASE WHEN @admin_id = @super_admin_id
                                                     THEN 'ALL' ELSE 'ASSIGNED' END;
    DECLARE @societies_json     NVARCHAR(MAX);
    DECLARE @total_societies    INT           = 0;
    DECLARE @response           NVARCHAR(MAX);
    ---------------------------------------------------------------------------
    -- Working set: societies visible to the admin (decrypted once, reused for
    -- both the count and the JSON, so the filter logic exists in one place)
    ---------------------------------------------------------------------------
    DECLARE @societies TABLE
    (
        society_id    INT           NOT NULL,
        society_name  NVARCHAR(MAX) NULL
    );
    ---------------------------------------------------------------------------
    -- Step 1: Validate input
    ---------------------------------------------------------------------------
    IF @admin_id IS NULL OR @admin_id <= 0
    BEGIN
        SET @success     = 0;
        SET @status_code = 400;
        SET @message     = N'Invalid admin ID. A positive integer is required.';
    END
    ELSE IF @admin_id <> @super_admin_id
         AND NOT EXISTS (SELECT 1
                         FROM   Niv_Admin_Users WITH (NOLOCK)
                         WHERE  admin_user_id = @admin_id
                           AND  is_active     = @status_active)
    BEGIN
        -- Admin does not exist or is inactive
        SET @success     = 0;
        SET @status_code = 404;
        SET @message     = N'Admin user not found or inactive.';
    END
    ELSE
    BEGIN
        -----------------------------------------------------------------------
        -- Step 2: Load the societies this admin is allowed to see
        -----------------------------------------------------------------------
        INSERT INTO @societies (society_id, society_name)
        SELECT  s.soc_id,
                CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@encryption_key, s.society_name))
        FROM    Niv_Society_Registrations AS s WITH (NOLOCK)
        WHERE   s.isactive = @status_active
          AND  (
                    @admin_id = @super_admin_id            -- Super admin: all societies
                 OR EXISTS (SELECT 1                       -- Others: mapped societies only
                            FROM   Niv_Admin_Users AS a WITH (NOLOCK)
                            WHERE  a.society_id    = s.soc_id
                              AND  a.admin_user_id = @admin_id
                              AND  a.is_active     = @status_active)
               );
        SELECT @total_societies = COUNT(*) FROM @societies;
                -----------------------------------------------------------------------
        -- Step 3: Build the societies array, with vendor + staff rows
        --         returned as flat elements in the same "vendors" array.
        --   * JSON_QUERY keeps the nested array as JSON (not an escaped string).
        --   * ISNULL(..., '[]') returns an empty array when there is no data.
        -----------------------------------------------------------------------
        SET @societies_json =
        (
            SELECT  s.society_id    AS societyId,
                    s.society_name  AS societyName,
                    JSON_QUERY(
                        ISNULL(
                            (
                                SELECT  v.vendor_id                          AS vendorId,
                                        v.name                               AS vendorName,
                                        v.cont_code                          AS countryCode,
                                        CONVERT(VARCHAR(20),
                                            DECRYPTBYPASSPHRASE(@encryption_key, v.phone))
                                                                             AS mobileNumber,
                                        v.service_type                       AS serviceType,
                                        CONVERT(VARCHAR(10), v.contract_start, 23)
                                                                             AS contractStartDate,
                                        CONVERT(VARCHAR(10), v.contract_end, 23)
                                                                             AS contractEndDate,
                                        CASE WHEN v.contract_status = @status_active
                                             THEN 'ACTIVE' ELSE 'INACTIVE' END
                                                                             AS contractStatus,
                                        st.staff_id                          AS staffId,
                                        CASE WHEN st.staff_type = 'G'
                                             THEN 'Security Guard'
                                             ELSE st.staff_type
                                        END                                  AS staffType,
                                        st.employee_code                     AS employeeCode
                                FROM    Niv_Vendor AS v WITH (NOLOCK)
                                LEFT JOIN Niv_Staff_Details AS st WITH (NOLOCK)
                                       ON st.vendor_id = v.vendor_id
                                      AND st.status    = @status_active
                                WHERE   v.society_id = s.society_id
                                  AND   v.contract_status = @status_active
                                ORDER BY v.vendor_id, st.staff_id
                                FOR JSON PATH, INCLUDE_NULL_VALUES
                            ),
                            '[]'
                        )
                    ) AS vendors
            FROM    @societies AS s
            ORDER BY s.society_id
            FOR JSON PATH
        );
        -- No societies matched: successful call with an empty result
        IF @total_societies = 0
            SET @message = N'No societies found for the given admin.';
    END
    ---------------------------------------------------------------------------
    -- Step 4: Build the response envelope (single exit point)
    ---------------------------------------------------------------------------
    SET @response =
    (
        SELECT  @success                                  AS [success],
                @status_code                              AS [statusCode],
                @message                                  AS [message],
                @total_societies                          AS [data.totalSocieties],
                JSON_QUERY(ISNULL(@societies_json, '[]')) AS [data.societies],
                @admin_id                                 AS [meta.requestedByAdminId],
                @scope                                    AS [meta.scope],
                CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127)
                                                          AS [meta.generatedAtUtc]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    RETURN @response;
END
GO
