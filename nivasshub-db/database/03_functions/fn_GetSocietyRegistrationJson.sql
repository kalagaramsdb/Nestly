/****** Object:  UserDefinedFunction [dbo].[fn_GetSocietyRegistrationJson]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Himasaiteja Tummala
-- Created:      Venkata Ramana
-- Create date:  2026/08/25
-- Modified:     2026/08/25 - Venkata Ramana
-- Description:  Returns a single society's registration contact details
--               (mobile number w/ country calling code, email, and
--               verification status flags) as a JSON object.
--               Only considers registrations that are in 'Pending' (isactive = 'P')
--               state, joined to an 'Active' (status = 'A') country reference row.
--
--               NOTE: This function assumes at most ONE matching row per
--               @society_id after the WHERE/JOIN filters. TOP 1 with an
--               ORDER BY has been added defensively so the FOR JSON PATH
--               WITHOUT_ARRAY_WRAPPER call cannot produce malformed JSON
--               if that assumption is ever violated (e.g. duplicate
--               'P' rows for the same society, or multiple active
--               countries with the same name).
--
-- Returns:      NVARCHAR(MAX) - a single JSON object string, e.g.
--               { "Mobile_Number": "+91 - 9876543210",
--                 "Email": "abc@example.com",
--                 "Mobile_Verification_Status": "Verified",
--                 "Mail_Verification_Status": "Not verified" }
--               Returns '{}' if no matching row is found.
--
-- Known limitations (not fixable inside a scalar UDF):
--   * DecryptByPassPhrase will throw an error (not return NULL) if a
--     row's con_mobile/con_email was not encrypted with the 'KTS'
--     passphrase, or is corrupt. Scalar UDFs cannot use TRY...CATCH,
--     RAISERROR, etc., so such a row will abort the whole function call
--     with an error rather than degrading gracefully. Callers should be
--     prepared to catch/handle that at the call site.
--   * The 'KTS' passphrase is hardcoded here as a string literal; from
--     a security standpoint this should come from a protected
--     configuration/secret store rather than being embedded in code.
-- =============================================
CREATE FUNCTION [dbo].[fn_GetSocietyRegistrationJson]
(
    @society_id INT
)
RETURNS NVARCHAR(MAX)
AS
BEGIN
    DECLARE @result NVARCHAR(MAX);
    SELECT @result = (
        SELECT TOP 1
            -- BUGFIX: decrypted varbinary must be converted to VARCHAR
            -- (byte-for-byte), NOT NVARCHAR (which reinterprets every
            -- 2 bytes as one wide char and produces garbage/mojibake).
            -- The VARCHAR result is then safely widened to NVARCHAR by
            -- CONCAT() when joined with the NVARCHAR literal ' - ',
            -- using a proper string conversion rather than a binary one.
            CONCAT(c.country_calling_code, ' - ',
                   CONVERT(VARCHAR(MAX), DecryptByPassPhrase('KTS', r.con_mobile))
            ) AS Mobile_Number,
            CONVERT(VARCHAR(MAX), DecryptByPassPhrase('KTS', r.con_email)) AS Email,
            CASE WHEN r.IsMobileVerified = 'Y' THEN 'Verified' ELSE 'Not verified' END
                AS Mobile_Verification_Status,
            CASE WHEN r.IsMailVerified = 'Y' THEN 'Verified' ELSE 'Not verified' END
                AS Mail_Verification_Status
        FROM Niv_Society_Registrations r
        INNER JOIN Niv_Country_List c
            ON c.country_name = r.country
        WHERE r.soc_id = @society_id
          AND r.isactive = 'P'
          AND c.status = 'A'
        ORDER BY r.soc_id
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    );
    RETURN ISNULL(@result, '{}');
END;
GO
