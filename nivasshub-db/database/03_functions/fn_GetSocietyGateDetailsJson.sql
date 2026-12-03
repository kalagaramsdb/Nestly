/****** Object:  UserDefinedFunction [dbo].[fn_GetSocietyGateDetailsJson]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:        Venkata Ramana
-- Created by:    Venkata Ramana
-- Create date:   2026-10-31
-- Modified by:   Venkata Ramana
-- Modified date: 2026-10-31
-- Description:   Returns active gate details grouped by society, as a JSON document.
--                * Super admin (AdminId = 21): all active societies and their active gates.
--                * Any other admin: only the society passed in @SocietyId.
--
-- Parameters:
--                @AdminId    INT - Id of the logged-in admin. 21 = super admin.
--                @SocietyId  INT - Society to fetch. Ignored for the super admin
--                                  (pass NULL or 0).
--
-- Returns:       NVARCHAR(MAX) - JSON document in this shape:
--                {
--                  "societies": [
--                    {
--                      "societyId": 1,
--                      "societyName": "Green Meadows",
--                      "gates": [
--                        {
--                          "gateName": "North Gate",
--                          "gateType": "Entry",
--                          "locationName": "North Entrance"
--                        },
--                        {
--                          "gateName": "Main Gate",
--                          "gateType": "Entry",
--                          "locationCoordinates": { "lat": 17.385044, "long": 78.486671 }
--                        }
--                      ]
--                    }
--                  ]
--                }
--                Notes:
--                * Per gate, only ONE of locationName / locationCoordinates is present
--                  (NULL values are omitted by FOR JSON PATH).
--                * A society with no active gates returns "gates": [].
--                * If nothing matches, returns {"societies":[]}.
--
-- Usage:
--                SELECT dbo.fn_GetSocietyGateDetailsJson(21, NULL);  -- all societies
--                SELECT dbo.fn_GetSocietyGateDetailsJson(5, 101);    -- society 101 only
--
-- Change log:
-- ---------------------------------------------------------------------------
-- Date         Author            Description
-- ---------------------------------------------------------------------------
-- 2026-10-31   Venkata Ramana    Initial version.
-- 2026-10-31   Venkata Ramana    Fixed garbled societyName: decrypt using
--                                VARCHAR(MAX) (not NVARCHAR) to match the
--                                original encryption data type.
-- 2026-10-31   Venkata Ramana    Split gate "location" into "locationCoordinates"
--                                (nested JSON object) and "locationName" (plain
--                                text) to avoid escaped JSON strings in output.
-- ---------------------------------------------------------------------------
-- =============================================
CREATE   FUNCTION [dbo].[fn_GetSocietyGateDetailsJson]
(
    @AdminId   INT,
    @SocietyId INT
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    -- -----------------------------------------------------------------
    -- Constants (avoids magic numbers scattered through the code)
    -- -----------------------------------------------------------------
    DECLARE @SuperAdminId INT     = 21;   -- Admin id that can see every society
    DECLARE @ActiveFlag   CHAR(1) = 'A';  -- Status/IsActive value meaning "active"
    -- -----------------------------------------------------------------
    -- Result holder
    -- -----------------------------------------------------------------
    DECLARE @Result NVARCHAR(MAX);
    -- -----------------------------------------------------------------
    -- Build JSON: one object per society, with its gates nested inside
    -- -----------------------------------------------------------------
    SET @Result =
    (
        SELECT
            soc.soc_id AS societyId,
            -- Society name is stored encrypted as VARCHAR (single-byte).
            -- It MUST be decrypted back to VARCHAR; converting to NVARCHAR
            -- pairs the bytes and produces garbled characters.
            CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE('KTS', soc.society_name)) AS societyName,
            -- Nested array of active gates for this society.
            -- JSON_QUERY + ISNULL ensures an empty array [] (not a missing key,
            -- and not an escaped string) when a society has no active gates.
            JSON_QUERY
            (
                ISNULL
                (
                    (
                        SELECT
                            gate.gate_id as gate_id,
                            gate.gate_name AS gateName,
                            gate.gate_type AS gateType,
                            -- Location stored as JSON text (e.g. {"lat":..,"long":..}):
                            -- emit as a real nested object instead of an escaped string.
                            CASE
                                WHEN ISJSON(gate.[location]) = 1
                                    THEN JSON_QUERY(gate.[location])
                                ELSE NULL
                            END AS locationCoordinates,
                            -- Location stored as plain text (e.g. "North Entrance"):
                            -- emit as a normal string.
                            CASE
                                WHEN ISJSON(gate.[location]) = 1
                                    THEN NULL
                                ELSE gate.[location]
                            END AS locationName
                        FROM dbo.Niv_Gate_Details AS gate WITH (NOLOCK)
                        WHERE gate.soc_id = soc.soc_id
                          AND gate.[status] = @ActiveFlag
                        ORDER BY gate.gate_name
                        FOR JSON PATH
                    ),
                    N'[]'
                )
            ) AS gates
        FROM dbo.Niv_Society_Registrations AS soc WITH (NOLOCK)
        WHERE soc.isactive = @ActiveFlag
          AND
          (
                @AdminId = @SuperAdminId   -- Super admin: all societies
             OR soc.soc_id = @SocietyId    -- Others: only the requested society
          )
        ORDER BY soc.soc_id
        FOR JSON PATH, ROOT('societies')
    );
    -- -----------------------------------------------------------------
    -- Never return NULL; always return valid JSON
    -- -----------------------------------------------------------------
    RETURN ISNULL(@Result, N'{"societies":[]}');
END
GO
