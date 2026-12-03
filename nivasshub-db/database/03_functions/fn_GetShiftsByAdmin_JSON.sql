/****** Object:  UserDefinedFunction [dbo].[fn_GetShiftsByAdmin_JSON]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
/*==============================================================================
  Function    : dbo.fn_GetShiftsByAdmin_JSON
  Purpose     : Returns shift details as a JSON array, filtered by admin user.
  Parameters  :
    @adminuserid  INT  - Logged-in admin's user id.
                         = 21  -> Super admin: returns shifts of ALL societies.
                         <> 21 -> Returns shifts of ONLY the society passed in
                                  @society_id.
    @society_id   INT  - Society to filter on. Ignored when @adminuserid = 21.
                         If NULL for a non-21 admin, an empty array [] is returned.
  Returns     : NVARCHAR(MAX) - JSON array. Each object has the keys:
                  shift_id, society_id, society_name, shift_name,
                  Shift_Start_Time, Shift_End_Time, shift_hours
                Returns '[]' when no rows match.
  Requires    : SQL Server 2016+ (FOR JSON PATH)
  Example     : SELECT dbo.fn_GetShiftsByAdmin_JSON(21, NULL);  -- all societies
                SELECT dbo.fn_GetShiftsByAdmin_JSON(105, 7);    -- society 7 only
==============================================================================*/
CREATE   FUNCTION [dbo].[fn_GetShiftsByAdmin_JSON]
(
    @adminuserid INT,           -- admin user id (21 = super admin)
    @society_id  INT = NULL     -- society filter, used only when admin <> 21
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    DECLARE @result NVARCHAR(MAX);   -- holds the final JSON string
    SET @result =
    (
        SELECT
            -- Primary key of the shift
            m.shift_id,
            -- Society the shift belongs to
            m.society_id,
            -- Society name is stored encrypted (passphrase 'KTS').
            -- A correlated subquery decrypts it and casts it back to text.
            -- Only ACTIVE societies (isactive = 'A') are considered; if the
            -- society is inactive, society_name comes back as NULL.
            (
                SELECT CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE('KTS', r.society_name))
                FROM Niv_Society_Registrations r WITH (NOLOCK)
                WHERE r.soc_id = m.society_id
                  AND r.isactive = 'A'
            ) AS society_name,
            -- Display name of the shift (e.g. Morning, Evening, Night)
            m.shift_name,
            -- Start and end times as HH:MM:SS text. Style 108 avoids the
            -- long "06:00:00.0000000" format that TIME gets in JSON output.
            CONVERT(VARCHAR(8), CONVERT(TIME, m.start_time), 108) AS Shift_Start_Time,
            CONVERT(VARCHAR(8), CONVERT(TIME, m.end_time),   108) AS Shift_End_Time,
            -- Shift duration in hours, rounded to 2 decimals (e.g. 8.50).
            -- Step 1: get the difference in minutes between start and end.
            -- Step 2: if end < start, the shift crosses midnight (e.g. 22:00
            --         to 06:00). The raw difference is then negative, so add
            --         1440 minutes (24 hours) to correct it.
            -- Step 3: divide by 60.0 (decimal) to convert minutes to hours.
            CAST(
                CASE
                    WHEN CONVERT(TIME, m.end_time) >= CONVERT(TIME, m.start_time)
                        -- Same-day shift
                        THEN DATEDIFF(MINUTE, CONVERT(TIME, m.start_time), CONVERT(TIME, m.end_time))
                    ELSE
                        -- Overnight shift: add 24 hours (1440 minutes)
                        DATEDIFF(MINUTE, CONVERT(TIME, m.start_time), CONVERT(TIME, m.end_time)) + 1440
                END / 60.0
            AS DECIMAL(5,2)) AS shift_hours
        FROM Niv_Shift_Master m WITH (NOLOCK)
        -- Access rule:
        --   Admin 21     -> condition is true for every row (all societies)
        --   Other admins -> only rows matching the supplied society_id
        WHERE @adminuserid = 21
           OR m.society_id = @society_id
        -- Convert the result set into a JSON array: [ {...}, {...} ]
        FOR JSON PATH
    );
    -- FOR JSON returns NULL when there are no rows.
    -- Return an empty array so callers always get valid JSON.
    RETURN ISNULL(@result, '[]');
END;
GO
