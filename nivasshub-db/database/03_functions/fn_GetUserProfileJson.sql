/****** Object:  UserDefinedFunction [dbo].[fn_GetUserProfileJson]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-11-01
-- Modified:    2026-11-01 - Venkata Ramana
-- Modified:    
-- Description: Returns the complete profile of an active user as a JSON
--              document: personal details (email and mobile decrypted),
--              society details, and every unit owned by the user's resident
--              record, each with its floor, tower and a formatted address
--              (unit number, floor name, tower name, society address).
--
-- Parameters:  @UserId INT  - Niv_Users.id of the user to look up.
--
-- Returns:     NVARCHAR(MAX) - JSON envelope in the following shape:
--              {
--                "success"   : true | false,
--                "statusCode": 200 | 400 | 404,
--                "message"   : "<human readable message>",
--                "data"      : {
--                  "user"    : { id, userCode, name, profilePicUrl, email,
--                                countryCode, mobileNumber },
--                  "society" : { id, addressLine, city, state, country,
--                                pincode, formattedAddress },
--                  "units"   : [ { unitId, unitNumber,
--                                  floor { id, name }, tower { id, name },
--                                  formattedAddress } ]
--                } | null,
--                "errors"    : [ { "code": "...", "message": "..." } ]
--              }
--
-- Normalization notes (BCNF):
--              * Every JSON entity (user, society, unit, floor, tower)
--                carries only attributes that depend on its own key.
--              * Society details appear once under data.society and are
--                NOT repeated inside each unit.
--              * Composite values are split into atomic fields
--                (countryCode / mobileNumber; addressLine / city / state ...).
--              * units[].formattedAddress is a derived, display-only field
--                kept because the business asked for it; remove it to get
--                a strictly normalized payload.
--
-- Usage:       SELECT dbo.fn_GetUserProfileJson(214) AS userJson;
--
-- Change log:
-- ---------------------------------------------------------------------------
-- Version  Date        Author           Description
-- ---------------------------------------------------------------------------
-- 1.0      2026-11-01  Venkata Ramana   Initial version.
-- 1.1      2026-11-01  Venkata Ramana   Added unit/floor/tower/society
--                                       address, standard JSON envelope,
--                                       input validation, BCNF-aligned
--                                       structure and bug fixes.
-- =============================================
CREATE   FUNCTION [dbo].[fn_GetUserProfileJson]
(
    @UserId INT
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    DECLARE @Result NVARCHAR(MAX);
    ---------------------------------------------------------------------
    -- 1. Input validation: reject NULL or non-positive identifiers.
    ---------------------------------------------------------------------
    IF @UserId IS NULL OR @UserId <= 0
    BEGIN
        SET @Result =
        (
            SELECT
                CAST(0 AS BIT)  AS [success],
                400             AS [statusCode],
                'Invalid request.' AS [message],
                NULL            AS [data],
                JSON_QUERY(
                    (
                        SELECT
                            'INVALID_USER_ID'                  AS [code],
                            'UserId must be a positive number.' AS [message]
                        FOR JSON PATH
                    )
                )               AS [errors]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
        RETURN @Result;
    END;
    ---------------------------------------------------------------------
    -- 2. Existence check: the user must exist and be active.
    ---------------------------------------------------------------------
    IF NOT EXISTS
    (
        SELECT 1
        FROM   Niv_Users WITH (NOLOCK)
        WHERE  id       = @UserId
          AND  isactive = 'A'
    )
    BEGIN
        SET @Result =
        (
            SELECT
                CAST(0 AS BIT)  AS [success],
                404             AS [statusCode],
                'User not found.' AS [message],
                NULL            AS [data],
                JSON_QUERY(
                    (
                        SELECT
                            'USER_NOT_FOUND'                         AS [code],
                            'No active user exists for the given id.' AS [message]
                        FOR JSON PATH
                    )
                )               AS [errors]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
        RETURN @Result;
    END;
    ---------------------------------------------------------------------
    -- 3. Success: build the profile and wrap it in the standard envelope.
    ---------------------------------------------------------------------
    SET @Result =
    (
        SELECT
            CAST(1 AS BIT)                         AS [success],
            200                                    AS [statusCode],
            'User profile retrieved successfully.' AS [message],
            JSON_QUERY
            (
                (
                    SELECT
                        -- User entity (depends on Niv_Users.id)
                        u.id                       AS [user.id],
                        u.user_id                  AS [user.userCode],
                        u.name                     AS [user.name],
                        u.profile_pic_url          AS [user.profilePicUrl],
                        CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE('KTS', u.email))
                                                   AS [user.email],
                        u.mobile_Country_Code      AS [user.countryCode],
                        CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE('KTS', u.mobile_number))
                                                   AS [user.mobileNumber],
                        -- Society entity (depends on Niv_Society_Registrations.soc_id)
                        sa.soc_id                  AS [society.id],
                        sa.address                 AS [society.addressLine],
                        sa.city                    AS [society.city],
                        sa.state                   AS [society.state],
                        sa.country                 AS [society.country],
                        sa.pincode                 AS [society.pincode],
                        sa.formatted_address       AS [society.formattedAddress],
                        -- Units owned by the user's resident record
                        JSON_QUERY
                        (
                            ISNULL
                            (
                                (
                                    SELECT
                                        un.units_id      AS [unitId],
                                        un.unit_number   AS [unitNumber],
                                        f.floor_id       AS [floor.id],
                                        f.floor_name     AS [floor.name],
                                        t.tower_id       AS [tower.id],
                                        t.tower_name     AS [tower.name],
                                        -- Derived display field:
                                        -- unit number + floor name + tower name + society address
                                        -- CONCAT_WS skips NULLs; NULLIF turns blanks into NULLs.
                                        CONCAT_WS
                                        (
                                            ', ',
                                            NULLIF(un.unit_number, ''),
                                            NULLIF(f.floor_name, ''),
                                            NULLIF(t.tower_name, ''),
                                            sa.formatted_address
                                        )                AS [formattedAddress]
                                    FROM       Niv_Residents       r  WITH (NOLOCK)
                                    INNER JOIN Niv_Units_Ownership o  WITH (NOLOCK)
                                            ON o.resident_id = r.residents_id
                                    INNER JOIN Niv_Units           un WITH (NOLOCK)
                                            ON un.units_id   = o.unit_id
                                           AND un.status     = 'A'
                                    LEFT  JOIN Niv_Floors          f  WITH (NOLOCK)
                                            ON f.floor_id    = un.floor_id
                                           AND f.isactive    = 'A'
                                    LEFT  JOIN Niv_Towers          t  WITH (NOLOCK)
                                            ON t.tower_id    = un.tower_id
                                           AND t.isactive    = 'A'
                                    WHERE      r.user_id     = u.id
                                      AND      r.is_active   = 'A'
                                    ORDER BY   t.tower_name, f.floor_name, un.unit_number
                                    FOR JSON PATH, INCLUDE_NULL_VALUES
                                ),
                                '[]'                     -- no units -> empty array
                            )
                        )                          AS [units]
                    FROM Niv_Users u WITH (NOLOCK)
                    OUTER APPLY
                    (
                        -- TOP (1) guards against duplicate society rows
                        -- which would otherwise duplicate the user row.
                        SELECT TOP (1)
                            s.soc_id,
                            s.address,
                            s.city,
                            s.state,
                            s.country,
                            s.pincode,
                            -- Format: address, city, state, country - pincode
                            CONCAT_WS
                            (
                                ' - ',
                                CONCAT_WS(', ', s.address, s.city, s.state, s.country),
                                s.pincode
                            ) AS formatted_address
                        FROM  Niv_Society_Registrations s WITH (NOLOCK)
                        WHERE s.soc_id   = u.soc_id
                          AND s.isactive = 'A'
                        ORDER BY s.soc_id
                    ) sa
                    WHERE u.id       = @UserId
                      AND u.isactive = 'A'
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                )
            )                                      AS [data],
            JSON_QUERY('[]')                       AS [errors]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    RETURN @Result;
END
GO
