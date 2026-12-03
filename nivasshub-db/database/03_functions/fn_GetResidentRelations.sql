/****** Object:  UserDefinedFunction [dbo].[fn_GetResidentRelations]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:        Venkata Ramana
-- Created By:    Venkata Ramana
-- Create Date:   2026-11-02
-- Modified By:   
-- Modified Date: 
-- Description:   Returns the active, non-self residents linked to a
--                primary contact as a JSON array. For each resident, the
--                display name comes from Niv_Users (joined on user_id)
--                and the relationship comes from Niv_Residents.
--
-- Parameters:    @UserId INT
--                    Primary contact identifier. Matched against
--                    Niv_Residents.primary_contact_id.
--
-- Returns:       NVARCHAR(MAX) - JSON array. Returns '[]' when no rows match.
--                Example:
--                [
--                    {"residentId":10130,"name":"test","relationship":"Brother"},
--                    {"residentId":10131,"name":"test","relationship":"Brother"}
--                ]
--
-- Usage:         SELECT dbo.fn_GetResidentRelations(261) AS ResidentsJson;
--
-- Tables Used:   dbo.Niv_Residents (resident -> primary contact, user, relationship)
--                dbo.Niv_Users     (user -> name)
--
-- Requirements:  SQL Server 2016 SP1 or later (CREATE OR ALTER, FOR JSON)
--
-- Change Log:
-- ---------------------------------------------------------------------------
-- Date         Author            Description
-- ---------------------------------------------------------------------------
-- 2026-11-02   Venkata Ramana    Initial version.
-- 2026-11-02   Venkata Ramana    Output changed from custom {{...}} string to
--                                JSON using FOR JSON PATH (camelCase keys).
-- 2026-11-02   Venkata Ramana    Fixed: NULL relationship rows were being
--                                dropped by the <> 'SELF' comparison.
-- 2026-11-02   Venkata Ramana    Fixed: returned NULL instead of '[]' when
--                                no rows matched.
-- 2026-11-02   Venkata Ramana    Fixed: manual string concatenation produced
--                                invalid output when names contained quotes
--                                or special characters.
-- ---------------------------------------------------------------------------
-- =============================================
CREATE   FUNCTION [dbo].[fn_GetResidentRelations]
(
    @UserId INT
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    DECLARE @Result NVARCHAR(MAX);
    SET @Result =
    (
        SELECT
            r.residents_id  AS residentId,
            u.name          AS name,
            r.relationship  AS relationship
        FROM dbo.Niv_Residents AS r WITH (NOLOCK)
        INNER JOIN dbo.Niv_Users AS u WITH (NOLOCK)
                ON u.id = r.user_id
               AND u.isactive = 'A'
        WHERE r.primary_contact_id = @UserId
          AND ISNULL(r.relationship, '') <> 'SELF'
          AND r.is_active = 'A'
        ORDER BY r.residents_id
        FOR JSON PATH, INCLUDE_NULL_VALUES
    );
    -- FOR JSON returns NULL when there are no rows; return an empty array instead
    RETURN ISNULL(@Result, '[]');
END
GO
