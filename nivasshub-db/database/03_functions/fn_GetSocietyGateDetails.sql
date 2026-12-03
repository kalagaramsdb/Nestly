/****** Object:  UserDefinedFunction [dbo].[fn_GetSocietyGateDetails]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created by:  Venkata Ramana
-- Create date: 2026-10-27
-- Modified by: Venkata Ramana
-- Modified on: 2026-10-27
-- Description: Returns society and gate details as a JSON response.
--              * Super admin (AdminId = 21): all active societies,
--                each with its active gates.
--              * Any other admin: only the society passed in @SocId,
--                with its active gates.
--
-- Parameters:
--   @AdminId INT - Id of the calling admin. Required.
--   @SocId   INT - Id of the society. Required unless @AdminId = 21
--                  (ignored for the super admin).
--
-- Returns:     NVARCHAR(MAX) - JSON envelope:
--   {
--     "status"  : "success" | "error",
--     "code"    : HTTP status code (200 | 400 | 404),
--     "message" : human readable message,
--     "data"    : [ { "societyId", "societyName", "gates": [ {...} ] } ] | null,
--     "meta"    : { "totalRecords", "timestamp" }
--   }
--
-- HTTP codes used:
--   200 OK          - Request succeeded (an empty list is still 200).
--   400 Bad Request - @AdminId missing/invalid, or @SocId missing/invalid
--                     for a non-super admin.
--   404 Not Found   - No active society found for the supplied @SocId.
--
-- Tables used:
--   Niv_Society_Registrations - Society master (society_name is encrypted).
--   Niv_Gate_Details          - Gate master (status 'A' = active).
--
-- Usage:
--   SELECT dbo.fn_GetSocietyGateDetails(21, NULL);  -- all societies
--   SELECT dbo.fn_GetSocietyGateDetails(5, 101);    -- society 101 only
--
-- Notes:
--   * Functions cannot use TRY...CATCH, so unexpected runtime errors (HTTP 500)
--     must be handled by the calling stored procedure / application layer.
--   * Society name is decrypted with DECRYPTBYPASSPHRASE; if the passphrase
--     is wrong, societyName is returned as null.
--
-- Change log:
-- ---------------------------------------------------------------------------
-- Date        | Author          | Description
-- ---------------------------------------------------------------------------
-- 2026-10-27  | Venkata Ramana  | Initial version.
-- 2026-10-27  | Venkata Ramana  | Added input validation, HTTP codes, standard
--             |                 | response envelope, camelCase keys, formatting.
-- ---------------------------------------------------------------------------
-- =============================================
CREATE   FUNCTION [dbo].[fn_GetSocietyGateDetails]
(
    @AdminId INT,
    @SocId   INT
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    -- -----------------------------------------
    -- Variable declarations
    -- -----------------------------------------
    DECLARE @SuperAdminId INT           = 21,
            @Status       VARCHAR(10)   = 'success',
            @Code         INT           = 200,
            @Message      NVARCHAR(200) = N'Society gate details retrieved successfully.',
            @Data         NVARCHAR(MAX) = NULL,
            @TotalRecords INT           = 0;
    -- -----------------------------------------
    -- Validation
    -- -----------------------------------------
    IF @AdminId IS NULL OR @AdminId <= 0
    BEGIN
        SELECT @Status  = 'error',
               @Code    = 400,
               @Message = N'AdminId is required and must be a positive number.';
    END
    ELSE IF @AdminId <> @SuperAdminId
        AND (@SocId IS NULL OR @SocId <= 0)
    BEGIN
        SELECT @Status  = 'error',
               @Code    = 400,
               @Message = N'SocId is required and must be a positive number.';
    END
    ELSE IF @AdminId <> @SuperAdminId
        AND NOT EXISTS
        (
            SELECT 1
            FROM   Niv_Society_Registrations WITH (NOLOCK)
            WHERE  soc_id   = @SocId
              AND  isactive = 'A'
        )
    BEGIN
        SELECT @Status  = 'error',
               @Code    = 404,
               @Message = N'No active society found for the given SocId.';
    END
    ELSE
    BEGIN
        -- -----------------------------------------
        -- Build data: societies with nested gates
        -- -----------------------------------------
        SET @Data =
        (
            SELECT
                s.soc_id AS societyId,
                CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE('KTS', s.society_name)) AS societyName,
                JSON_QUERY
                (
                    ISNULL
                    (
                        (
                            SELECT
                                g.gate_id   AS gateId,
                                g.gate_name AS gateName,
                                g.gate_type AS gateType,
                                g.location  AS location
                            FROM   Niv_Gate_Details g WITH (NOLOCK)
                            WHERE  g.soc_id = s.soc_id
                              AND  g.status = 'A'
                            ORDER BY g.gate_id
                            FOR JSON PATH
                        ),
                        '[]'
                    )
                ) AS gates
            FROM   Niv_Society_Registrations s WITH (NOLOCK)
            WHERE  s.isactive = 'A'
              AND  (@AdminId = @SuperAdminId OR s.soc_id = @SocId)
            ORDER BY s.soc_id
            FOR JSON PATH
        );
        -- An empty result must be an empty array, never null
        SET @Data         = ISNULL(@Data, '[]');
        SET @TotalRecords = (SELECT COUNT(*) FROM OPENJSON(@Data));
        IF @TotalRecords = 0
            SET @Message = N'No records found.';
    END
    -- -----------------------------------------
    -- Build the final response envelope
    -- -----------------------------------------
    RETURN
    (
        SELECT
            @Status                  AS [status],
            @Code                    AS [code],
            @Message                 AS [message],
            JSON_QUERY(@Data)        AS [data],
            @TotalRecords            AS [meta.totalRecords],
            CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z' AS [meta.timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
END
GO
