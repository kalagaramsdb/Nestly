/****** Object:  UserDefinedFunction [dbo].[fn_GetSocietyTowerSlotData]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-11-05
-- Modified:    
-- Modified:    
-- Description: Returns the active societies (with their active towers) and the
--              list of parking slot types as a single JSON response envelope.
--
--              Access rules:
--                - @AdminId = 21 (super admin) : all active societies are returned.
--                - Any other @AdminId          : only the society passed in @SocId.
--
-- Parameters:  @AdminId INT      - Id of the logged-in admin (required).
--              @SocId   INT      - Society id; required when @AdminId is not 21.
--
-- Returns:     NVARCHAR(MAX) JSON document:
--              {
--                "success"    : true | false,
--                "statusCode" : 200 | 400 | 404,
--                "message"    : "<human readable message>",
--                "data"       : { "societies": [ { ..., "towers": [ ... ] } ],
--                                 "slotTypes": [ ... ] } | null,
--                "errors"     : [ { "code", "field", "message" } ] | null,
--                "timestamp"  : "<UTC, ISO 8601>"
--              }
--
-- Notes:       - Functions cannot use TRY/CATCH or RAISERROR, so validation
--                failures are reported inside the JSON envelope.
--              - The passphrase must stay VARCHAR, because DECRYPTBYPASSPHRASE
--                produces different keys for VARCHAR and NVARCHAR passphrases.
--
-- Usage:       SELECT dbo.fn_GetSocietyTowerSlotData(21, NULL);  -- all societies
--              SELECT dbo.fn_GetSocietyTowerSlotData(7, 5);      -- society 5 only
--
-- Change log
-- ---------------------------------------------------------------------------
-- Date         Author            Description
-- ---------------------------------------------------------------------------
-- 2026-11-05   Venkata Ramana    Initial version.
-- 
-- =============================================
CREATE   FUNCTION [dbo].[fn_GetSocietyTowerSlotData]
(
    @AdminId INT,
    @SocId   INT = NULL
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    ---------------------------------------------------------------------------
    -- Constants and working variables
    ---------------------------------------------------------------------------
    DECLARE @SuperAdminId INT          = 21;
    DECLARE @ActiveFlag   CHAR(1)      = 'A';
    DECLARE @Passphrase   VARCHAR(128) = 'KTS';
    DECLARE @Timestamp    VARCHAR(30)  = CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z';
    DECLARE @StatusCode   INT          = 200;
    DECLARE @Message      NVARCHAR(200) = N'Data retrieved successfully.';
    DECLARE @Societies    NVARCHAR(MAX);
    DECLARE @SlotTypes    NVARCHAR(MAX);
    DECLARE @Data         NVARCHAR(MAX);
    DECLARE @Errors       NVARCHAR(MAX);
    DECLARE @Response     NVARCHAR(MAX);
    ---------------------------------------------------------------------------
    -- Input validation
    ---------------------------------------------------------------------------
    IF @AdminId IS NULL
    BEGIN
        SET @StatusCode = 400;
        SET @Message    = N'Invalid request.';
        SET @Errors     = N'[{"code":"ADMIN_ID_REQUIRED","field":"adminId","message":"adminId is required."}]';
    END
    ELSE IF @AdminId <> @SuperAdminId AND @SocId IS NULL
    BEGIN
        SET @StatusCode = 400;
        SET @Message    = N'Invalid request.';
        SET @Errors     = N'[{"code":"SOCIETY_ID_REQUIRED","field":"socId","message":"socId is required for non super-admin users."}]';
    END
    ELSE IF @AdminId <> @SuperAdminId
        AND NOT EXISTS
        (
            SELECT 1
            FROM dbo.Niv_Society_Registrations AS s WITH (NOLOCK)
            WHERE s.soc_id   = @SocId
              AND s.isactive = @ActiveFlag
        )
    BEGIN
        SET @StatusCode = 404;
        SET @Message    = N'Society not found.';
        SET @Errors     = N'[{"code":"SOCIETY_NOT_FOUND","field":"socId","message":"No active society exists for the given socId."}]';
    END
    ELSE
    BEGIN
        -----------------------------------------------------------------------
        -- Societies { towers }
        -----------------------------------------------------------------------
        SET @Societies =
        (
            SELECT
                s.soc_id AS socId,
                CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@Passphrase, s.society_name)) AS societyName,
                JSON_QUERY(ISNULL(
                (
                    SELECT
                        t.tower_id   AS towerId,
                        t.tower_name AS towerName,
                        t.tower_code AS towerCode
                    FROM dbo.Niv_Towers AS t WITH (NOLOCK)
                    WHERE t.soc_id   = s.soc_id
                      AND t.isactive = @ActiveFlag
                    ORDER BY t.tower_name
                    FOR JSON PATH
                ), N'[]')) AS towers
            FROM dbo.Niv_Society_Registrations AS s WITH (NOLOCK)
            WHERE s.isactive = @ActiveFlag
              AND (@AdminId = @SuperAdminId OR s.soc_id = @SocId)
            ORDER BY s.soc_id
            FOR JSON PATH
        );
        -----------------------------------------------------------------------
        -- Slot types
        -----------------------------------------------------------------------
        SET @SlotTypes =
        (
            SELECT
                v.SlotType        AS slotType,
                v.SlotDisplayName AS slotDisplayName
            FROM (VALUES
                    ('2W',    'Two Wheeler'),
                    ('4W',    'Four Wheeler'),
                    ('4W_EV', 'Four Wheeler EV Slot'),
                    ('V',     'Visitor Slot')
                 ) AS v (SlotType, SlotDisplayName)
            FOR JSON PATH
        );
        -----------------------------------------------------------------------
        -- Data payload
        -----------------------------------------------------------------------
        SET @Data =
        (
            SELECT
                JSON_QUERY(ISNULL(@Societies, N'[]')) AS societies,
                JSON_QUERY(ISNULL(@SlotTypes, N'[]')) AS slotTypes
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );
    END;
    ---------------------------------------------------------------------------
    -- Response envelope
    ---------------------------------------------------------------------------
    SET @Response =
    (
        SELECT
            CAST(CASE WHEN @StatusCode = 200 THEN 1 ELSE 0 END AS BIT) AS success,
            @StatusCode                                                AS statusCode,
            @Message                                                   AS message,
            JSON_QUERY(@Data)                                          AS data,
            JSON_QUERY(@Errors)                                        AS errors,
            @Timestamp                                                 AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    RETURN @Response;
END
GO
