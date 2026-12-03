/****** Object:  UserDefinedFunction [dbo].[fn_GetShiftsByAdmin]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE FUNCTION [dbo].[fn_GetShiftsByAdmin]
(
    @adminuserid INT,
    @society_id  INT = NULL   -- used only when @adminuserid <> 21
)
RETURNS TABLE
AS
RETURN
(
    SELECT
        m.shift_id,
        m.society_id,
        (
            SELECT CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE('KTS', r.society_name))
            FROM Niv_Society_Registrations r WITH (NOLOCK)
            WHERE r.soc_id = m.society_id
              AND r.isactive = 'A'
        ) AS society_name,
        m.shift_name,
        CONVERT(TIME, m.start_time) AS Shift_Start_Time,
        CONVERT(TIME, m.end_time)   AS Shift_End_Time,
        CAST(
            CASE
                WHEN CONVERT(TIME, m.end_time) >= CONVERT(TIME, m.start_time)
                    THEN DATEDIFF(MINUTE, CONVERT(TIME, m.start_time), CONVERT(TIME, m.end_time))
                ELSE DATEDIFF(MINUTE, CONVERT(TIME, m.start_time), CONVERT(TIME, m.end_time)) + 1440
            END / 60.0
        AS DECIMAL(5,2)) AS shift_hours
    FROM Niv_Shift_Master m WITH (NOLOCK)
    WHERE @adminuserid = 21
       OR m.society_id = @society_id
);
GO
