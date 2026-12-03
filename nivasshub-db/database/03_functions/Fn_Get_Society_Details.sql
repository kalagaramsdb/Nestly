/****** Object:  UserDefinedFunction [dbo].[Fn_Get_Society_Details]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  2026-10-28
-- Modified by:  
-- Modified date:
-- Description:  Returns active societies together with their active shifts,
--               gates and security guards as a single JSON document.
--
--               Access rules:
--                 * @AdminId = 21 (super admin)  -> all active societies.
--                 * Any other admin              -> only the society passed in @SocietyId.
--
-- Parameters:   @AdminId    INT  - Id of the calling admin (required).
--               @SocietyId  INT  - Id of the society (required unless @AdminId = 21).
--
-- Returns:      NVARCHAR(MAX) containing one JSON object in the shape:
--               {
--                 "success"    : true | false,
--                 "statusCode" : 200 | 400 | 404,
--                 "message"    : "...",
--                 "data"       : { "societies": [ { societyId, societyName,
--                                                   shifts[], gates[], guards[] } ] },
--                 "errors"     : null | [ { "code": "...", "message": "..." } ],
--                 "meta"       : { "totalRecords": n, "generatedAtUtc": "..." }
--               }
--
-- Usage:        SELECT dbo.Fn_Get_Society_Details(21, NULL);   -- all societies
--               SELECT dbo.Fn_Get_Society_Details(5, 101);     -- only society 101
--
-- Limitations:  User-defined functions cannot use TRY/CATCH, so the 500
--               (unexpected error) response is not produced here. The caller
--               must wrap the call in TRY/CATCH if it needs one.
--
-- Change log
-- ---------------------------------------------------------------------------
-- Date        Author           Description
-- ---------------------------------------------------------------------------
-- 2026-10-28  Venkata Ramana   Initial version (stored procedure).
-- 2026-10-28  Venkata Ramana   Converted to a scalar function; added input
--                              validation, standard response envelope, empty
--                              arrays instead of missing keys, ANSI joins,
--                              camelCase JSON keys.
-- 2026-10-28  Venkata Ramana   Fixed societyName decryption: convert to VARCHAR(MAX)
--                              (data is encrypted as VARCHAR); NVARCHAR caused garbled text.
-- ---------------------------------------------------------------------------
-- =============================================
CREATE   FUNCTION [dbo].[Fn_Get_Society_Details]
(
    @AdminId   INT,
    @SocietyId INT = NULL
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    ------------------------------------------------------------------
    -- Constants
    ------------------------------------------------------------------
    -- NOTE: Move the super admin id to a role/config table and the
    --       passphrase to a secure store (e.g. Key Vault) when possible.
    DECLARE @SuperAdminId INT           = 21;
    DECLARE @Passphrase   NVARCHAR(128) = N'KTS';
    ------------------------------------------------------------------
    -- Response variables (one output statement at the end)
    ------------------------------------------------------------------
    DECLARE @Success      BIT           = 1;
    DECLARE @StatusCode   INT           = 200;
    DECLARE @Message      NVARCHAR(200) = N'Society details retrieved successfully.';
    DECLARE @Societies    NVARCHAR(MAX) = N'[]';
    DECLARE @Errors       NVARCHAR(MAX) = NULL;
    DECLARE @TotalRecords INT           = 0;
    DECLARE @Response     NVARCHAR(MAX);
    ------------------------------------------------------------------
    -- 1. Input validation
    ------------------------------------------------------------------
    IF @AdminId IS NULL
    BEGIN
        SET @Success    = 0;
        SET @StatusCode = 400;
        SET @Message    = N'Validation failed.';
        SET @Errors     = N'[{"code":"ADMIN_ID_REQUIRED","message":"AdminId is required."}]';
    END
    ELSE IF @AdminId <> @SuperAdminId AND @SocietyId IS NULL
    BEGIN
        SET @Success    = 0;
        SET @StatusCode = 400;
        SET @Message    = N'Validation failed.';
        SET @Errors     = N'[{"code":"SOCIETY_ID_REQUIRED","message":"SocietyId is required for this admin."}]';
    END
    ELSE
    BEGIN
        --------------------------------------------------------------
        -- 2. Build the societies array
        --    JSON_QUERY keeps each child array as nested JSON
        --    (not an escaped string); ISNULL gives [] when empty.
        --------------------------------------------------------------
        SET @Societies =
        (
            SELECT
                sr.soc_id AS societyId,
                CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@Passphrase, sr.society_name)) AS societyName,
                -- Active shifts of the society
                JSON_QUERY(ISNULL((
                    SELECT
                        sm.shift_name AS shiftName,
                        sm.start_time AS startTime,
                        sm.end_time   AS endTime
                    FROM dbo.Niv_Shift_Master AS sm WITH (NOLOCK)
                    WHERE sm.society_id = sr.soc_id
                      AND sm.status     = 'A'
                    FOR JSON PATH
                ), N'[]')) AS shifts,
                -- Active gates of the society
                JSON_QUERY(ISNULL((
                    SELECT
                        gd.gate_name AS gateName,
                        gd.gate_type AS gateType,
                        gd.location  AS location
                    FROM dbo.Niv_Gate_Details AS gd WITH (NOLOCK)
                    WHERE gd.soc_id = sr.soc_id
                      AND gd.status = 'A'
                    FOR JSON PATH
                ), N'[]')) AS gates,
                -- Active guards (staff type 'G') under active vendor contracts
                JSON_QUERY(ISNULL((
                    SELECT
                        sd.staff_id AS staffId,
                        v.name      AS vendorName
                    FROM dbo.Niv_Vendor AS v WITH (NOLOCK)
                    INNER JOIN dbo.Niv_Staff_Details AS sd WITH (NOLOCK)
                            ON sd.vendor_id = v.vendor_id
                    WHERE v.society_id      = sr.soc_id
                      AND v.contract_status = 'A'
                      AND sd.status         = 'A'
                      AND sd.staff_type     = 'G'
                    FOR JSON PATH
                ), N'[]')) AS guards
            FROM dbo.Niv_Society_Registrations AS sr WITH (NOLOCK)
            WHERE sr.isactive = 'A'
              AND (@AdminId = @SuperAdminId OR sr.soc_id = @SocietyId)
            ORDER BY sr.soc_id
            FOR JSON PATH
        );
        SET @Societies    = ISNULL(@Societies, N'[]');
        SET @TotalRecords = (SELECT COUNT(*) FROM OPENJSON(@Societies));
        --------------------------------------------------------------
        -- 3. Nothing found
        --------------------------------------------------------------
        IF @TotalRecords = 0
        BEGIN
            SET @Success    = 0;
            SET @StatusCode = 404;
            SET @Message    = N'No active society found.';
            SET @Errors     = N'[{"code":"SOCIETY_NOT_FOUND","message":"No active society matches the request."}]';
        END
    END
    ------------------------------------------------------------------
    -- 4. Build the final JSON response
    ------------------------------------------------------------------
    SET @Response =
    (
        SELECT
            @Success    AS success,
            @StatusCode AS statusCode,
            @Message    AS message,
            JSON_QUERY((SELECT JSON_QUERY(@Societies) AS societies
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)) AS data,
            JSON_QUERY(@Errors) AS errors,
            JSON_QUERY((SELECT @TotalRecords AS totalRecords,
                               CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z' AS generatedAtUtc
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)) AS meta
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    RETURN @Response;
END
GO
