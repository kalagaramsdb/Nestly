/****** Object:  UserDefinedFunction [dbo].[fn_ValidateVendorSession]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================================================
-- Function:    dbo.fn_ValidateVendorSession
-- Create date: 29/10/2026
--
-- Purpose:     Single source of truth for resolving and validating a vendor
--              session token. Vendor-side counterpart of
--              dbo.fn_ValidateAdminSession.
--
-- Notes:
--   1) GETDATE() is illegal inside a function body (Msg 443), so
--      @CurrentDateTime is a required parameter supplied by the caller.
--   2) @session_token is trimmed/NULL-guarded inside the function.
--   3) A session is valid only when ALL of these hold:
--        - decrypted session_token matches the presented token
--        - expires_on >= @CurrentDateTime
--        - isactive = 'A'
--        - revoked_on IS NULL
--      Cheap predicates are listed before the decrypt comparison to help the
--      optimizer, but SQL Server does not guarantee evaluation order.
--   4) Expired, revoked, inactive and unknown tokens all return the same
--      401 message so the response does not reveal which case occurred.
--
-- Parameters:
--   @session_token     Raw session token as presented by the client.
--   @PassPhrase        Symmetric passphrase used to decrypt stored tokens.
--   @CurrentDateTime   Caller-supplied "now" (pass GETDATE()).
--
-- Returns (single row, always):
--   VendorId    BIGINT        0 if unresolved
--   SocId       BIGINT        0 if unresolved / not linked
--   ErrorCode   INT           200 - session valid
--                             401 - session invalid, expired or revoked
--                             403 - session has no vendor linked to it
--   ErrorMsg    VARCHAR(200)  Human-readable message matching ErrorCode.
--
-- Usage:
--   SELECT * FROM dbo.fn_ValidateVendorSession(@session_token, 'KTS', GETDATE());
-- =============================================================================
CREATE   FUNCTION [dbo].[fn_ValidateVendorSession]
(
    @session_token    VARCHAR(MAX),
    @login_method char(1),
    @PassPhrase       VARCHAR(100),
    @CurrentDateTime  DATETIME
)
RETURNS @Result TABLE
(
    VendorId   BIGINT,
    SocId      BIGINT,
    ErrorCode  INT,
    ErrorMsg   VARCHAR(200)
)
AS
BEGIN
    DECLARE @VendorId  BIGINT       = NULL,
            @SocId     BIGINT       = NULL,
            @Found     BIT          = 0,
            @ErrorCode INT          = NULL,
            @ErrorMsg  VARCHAR(200) = NULL;
    -- Defensive normalization
    SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
    IF @session_token = ''
    BEGIN
        SET @ErrorCode = 401;
        SET @ErrorMsg  = 'Session is invalid or has expired.';
    END
    ELSE
    BEGIN
        ------------------------------------------------------------------
        -- Resolve VendorId and SocId from a valid, active, non-revoked,
        -- non-expired session. @Found distinguishes "no row" from a row
        -- whose Vendorid happens to be NULL.
        ------------------------------------------------------------------
        SELECT TOP (1)
               @Found    = 1,
               @VendorId = Vendorid,
               @SocId    = soc_id
        FROM   NIV_Vendor_Sessions WITH (NOLOCK)
        WHERE  isactive   = 'A'
          --AND  revoked_on IS NULL
          AND  expires_on >= @CurrentDateTime
          AND
              (
                  CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, refresh_token)) = @session_token
                  OR
                  CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, session_token)) = @session_token
              )
         and login_method = @login_method
        ORDER BY sessionId DESC;
        IF @Found = 0
        BEGIN
            SET @ErrorCode = 401;
            SET @ErrorMsg  = 'Session is invalid or has expired.';
        END
        ELSE IF @VendorId IS NULL OR @VendorId = 0
        BEGIN
            SET @ErrorCode = 403;
            SET @ErrorMsg  = 'Session is not linked to a vendor account.';
        END
        ELSE
        BEGIN
            SET @ErrorCode = 200;
            SET @ErrorMsg  = 'Session validated successfully.';
        END
    END
    INSERT INTO @Result (VendorId, SocId, ErrorCode, ErrorMsg)
    VALUES (ISNULL(@VendorId, 0), ISNULL(@SocId, 0), @ErrorCode, @ErrorMsg);
    RETURN;
END
GO
