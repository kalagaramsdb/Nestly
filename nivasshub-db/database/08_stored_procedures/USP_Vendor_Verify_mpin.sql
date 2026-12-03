/****** Object:  StoredProcedure [dbo].[USP_Vendor_Verify_mpin]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-10-31
-- Modified:    Venkata Ramana (MPIN handled as 4-digit string - see Change log)
-- Modified:    <name / date of next change>
-- Description: Verifies a vendor's MPIN for an existing (pending) vendor session.
--              Steps, executed in order; the first failure is the one returned:
--                1. Trim and validate the input parameters.
--                2. Validate the IP address format (IPv4 or IPv6).
--                3. Validate the session token (dbo.fn_ValidateVendorSession).
--                4. Confirm the society is active.
--                5. Confirm the MPIN matches the vendor's active MPIN.
--                6. Issue a new encrypted refresh token and extend the session
--                   expiry (single transaction).
--              Any unexpected error is rolled back, written to dbo.Niv_Error_Log
--              and returned to the caller as a generic HTTP 500 response.
--
-- Parameters:  @session_token  Session token issued at login (required)
--              @vendormpin     Vendor MPIN as text, exactly 4 digits, leading
--                              zeros allowed, e.g. '0124' (required)
--              @dinfo          Device information (required)
--              @ipadd          Client IP address, IPv4 or IPv6 (required)
--
-- Returns:     One row with two columns:
--                http_status  INT            HTTP status code of the outcome
--                response     NVARCHAR(MAX)  JSON body, shape below
--
--              Success (200):
--              {
--                "success": true,
--                "status": 200,
--                "message": "MPIN verified successfully.",
--                "data":  { "refresh_token": "...", "expires_on": "2026-11-10T10:30:00" },
--                "error": null,
--                "meta":  { "trace_id": "GUID", "timestamp": "2026-10-31T10:30:00" }
--              }
--
--              Failure (4xx / 5xx):
--              {
--                "success": false,
--                "status": 401,
--                "message": "Invalid MPIN.",
--                "data": null,
--                "error": { "code": "INVALID_MPIN", "field": null, "message": "Invalid MPIN." },
--                "meta":  { "trace_id": "GUID", "timestamp": "..." }
--              }
--
--              HTTP codes used:
--                200 OK                      MPIN verified, refresh token issued
--                400 Bad Request             Missing / malformed input (incl. MPIN and IP address)
--                401 Unauthorized            Invalid session, invalid MPIN, session not found
--                403 Forbidden               Session forbidden, or society inactive / invalid
--                500 Internal Server Error   Unexpected failure (logged in Niv_Error_Log)
--
-- Change log:
--   31-OCT-2026    Venkata Ramana  Initial version.
--   31-Oct-2026     Refactor:
--                   - FIX  @Now was declared twice (compile error); now declared once.
--                   - FIX  The ELSE branch ran on every non-failing path, so a valid MPIN
--                          still returned "Invalid MPIN" and the UPDATE also ran after
--                          earlier failures (e.g. invalid session with VendorId = 0).
--                          Success path is now explicit and runs only when no error is set.
--                   - FIX  Removed the leftover SSMS template line
--                          "SELECT <@Param1, sysname, @p1>, ..." (syntax error).
--                   - FIX  Error field 'guardtoken' (copy-paste from the guard check-in
--                          procedure) corrected to 'session_token'.
--                   - FIX  Removed unused guard / shift / duty / gate variables and
--                          unused token variables.
--                   - FIX  @SessionDays was declared but 10 was hard-coded; the variable
--                          is now used.
--                   - FIX  UPDATE row count is checked; 0 rows now returns 401
--                          instead of a false success.
--                   - FIX  Removed WITH (NOLOCK) on security tables (dirty reads could
--                          accept or reject a MPIN incorrectly).
--                   - FIX  CONVERT replaced with TRY_CONVERT so a corrupt MPIN row
--                          cannot raise a conversion error.
--                   - NEW  TRY...CATCH with explicit BEGIN TRAN / COMMIT / ROLLBACK and
--                          SET XACT_ABORT ON.
--                   - NEW  Errors written to dbo.Niv_Error_Log.
--                   - NEW  Standard JSON envelope (success, status, message, data,
--                          error, meta) and plain HTTP status codes.
--                   - NEW  Objects schema-qualified (dbo.); code normalised, indented
--                          and spelling corrected.
--   31-Oct-2026     MPIN fix:
--                   - FIX  The MPIN is stored encrypted from TEXT (e.g. '0124'), not from
--                          an INT. Converting the decrypted bytes to INT produced a
--                          meaningless number (808530484) so a correct MPIN was always
--                          rejected as "Invalid MPIN". The comparison is now text to text.
--                   - FIX  @vendormpin changed from INT to VARCHAR(20) so leading zeros
--                          survive ('0124'). VARCHAR(20), not (4), so over-long input is
--                          rejected by validation instead of being silently truncated.
--                   - FIX  MPIN '0000' is now accepted; the old "= 0 means missing"
--                          check is replaced by empty-string / format checks.
--                   - NEW  MPIN format validation: exactly 4 digits (400 VALIDATION_ERROR).
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Vendor_Verify_mpin]
    @session_token  VARCHAR(MAX),
    @vendormpin     VARCHAR(20),
    @dinfo          VARCHAR(100),
    @ipadd          VARCHAR(100)
AS
BEGIN
    -- Suppress "rows affected" messages and roll back automatically on run-time errors.
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    ---------------------------------------------------------------------------
    -- Configuration
    -- NOTE: the passphrase is hard-coded as in the original. Move it to a
    --       secured store (e.g. a key / Key Vault / config table with restricted
    --       access) when possible.
    ---------------------------------------------------------------------------
    DECLARE @PassPhrase   VARCHAR(100) = 'KTS';   -- Passphrase for MPIN and token encryption
    DECLARE @SessionDays  INT          = 10;      -- Session validity in days
    ---------------------------------------------------------------------------
    -- Time (captured once so every step sees the same moment)
    -- NOTE: GETDATE() is kept for consistency with existing columns; prefer
    --       SYSUTCDATETIME() for new tables.
    ---------------------------------------------------------------------------
    DECLARE @Now        DATETIME = GETDATE();
    DECLARE @ExpiresOn  DATETIME = DATEADD(DAY, @SessionDays, @Now);
    ---------------------------------------------------------------------------
    -- Response / tracing
    -- @HttpStatus = NULL means "no outcome yet"; every step runs only while it
    -- is still NULL, so the first failure is the one returned.
    ---------------------------------------------------------------------------
    DECLARE @TraceId       UNIQUEIDENTIFIER = NEWID();
    DECLARE @ProcName      NVARCHAR(400)    = QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    DECLARE @HttpStatus    INT              = NULL;
    DECLARE @ErrorCode     VARCHAR(50)      = NULL;   -- Machine-readable error identifier
    DECLARE @ErrorField    VARCHAR(50)      = NULL;   -- Offending input, when applicable
    DECLARE @Message       NVARCHAR(500)    = NULL;   -- Human-readable message
    DECLARE @DataJson      NVARCHAR(MAX)    = NULL;
    DECLARE @ErrorJson     NVARCHAR(MAX)    = NULL;
    DECLARE @ResponseJson  NVARCHAR(MAX)    = NULL;
    ---------------------------------------------------------------------------
    -- Error capture (CATCH block)
    ---------------------------------------------------------------------------
    DECLARE @ErrNumber   INT            = NULL;
    DECLARE @ErrMessage  NVARCHAR(4000) = NULL;
    DECLARE @ErrLine     INT            = NULL;
    ---------------------------------------------------------------------------
    -- IP validation helpers
    ---------------------------------------------------------------------------
    DECLARE @IsValidIp      BIT          = 0;
    DECLARE @ColonCount     INT          = 0;
    DECLARE @DblColonCount  INT          = 0;
    DECLARE @V6Left         VARCHAR(100) = NULL;
    DECLARE @V6Right        VARCHAR(100) = NULL;
    DECLARE @V6Pos          INT          = 0;
    ---------------------------------------------------------------------------
    -- Session / vendor working variables
    ---------------------------------------------------------------------------
    DECLARE @FnErrorCode           INT           = NULL;
    DECLARE @FnErrorMsg            VARCHAR(200)  = NULL;
    DECLARE @VendorId              BIGINT        = 0;
    DECLARE @SocietyId             BIGINT        = 0;
    DECLARE @RowsAffected          INT           = 0;
    DECLARE @PlainRefreshToken     VARCHAR(500)  = NULL;
    DECLARE @EncryptedRefreshToken VARBINARY(MAX) = NULL;
    BEGIN TRY
        -----------------------------------------------------------------------
        -- 1. Normalise and validate input parameters
        -----------------------------------------------------------------------
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        SET @vendormpin    = LTRIM(RTRIM(ISNULL(@vendormpin, '')));
        IF @session_token = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'session_token';
            SET @Message    = N'Invalid session.';
        END
        ELSE IF @vendormpin = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'vendormpin';
            SET @Message    = N'Enter MPIN.';
        END
        ELSE IF @vendormpin NOT LIKE '[0-9][0-9][0-9][0-9]'
        BEGIN
            -- Exactly 4 digits; anything longer, shorter or non-numeric is rejected.
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'vendormpin';
            SET @Message    = N'MPIN must be exactly 4 digits.';
        END
        ELSE IF LEN(@vendormpin) <> 4
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'vendormpin';
            SET @Message    = N'MPIN must be exactly 4 characters.';
        END
        ELSE IF @vendormpin LIKE '%[^0-9]%'
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'vendormpin';
            SET @Message    = N'MPIN must contain digits only.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'ipadd';
            SET @Message    = N'Request declined. IP address is required.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'dinfo';
            SET @Message    = N'Request declined. Device information is required.';
        END
        -----------------------------------------------------------------------
        -- 2. Validate IP address format (IPv4 or IPv6)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SET @ColonCount = LEN(@ipadd) - LEN(REPLACE(@ipadd, ':', ''));
            -- The longest valid textual IPv6 address is 45 characters.
            IF LEN(@ipadd) <= 45
            BEGIN
                IF @ipadd LIKE '%.%' AND @ColonCount = 0
                BEGIN
                    -- IPv4: exactly 3 dots, digits and dots only, four octets of
                    -- 1-3 digits, each 0-255, no leading zeros. Empty octets
                    -- (e.g. "1..2.3" or ".1.2.3") are caught by LEN(s.value) = 0.
                    IF (LEN(@ipadd) - LEN(REPLACE(@ipadd, '.', ''))) = 3
                       AND @ipadd NOT LIKE '%[^0-9.]%'
                       AND NOT EXISTS (
                               SELECT 1
                               FROM   STRING_SPLIT(@ipadd, '.') AS s
                               WHERE  LEN(s.value) = 0
                                  OR  LEN(s.value) > 3
                                  OR  TRY_CAST(s.value AS INT) > 255
                                  OR (LEN(s.value) > 1 AND LEFT(s.value, 1) = '0')
                           )
                    BEGIN
                        SET @IsValidIp = 1;
                    END
                END
                ELSE IF @ColonCount >= 2 AND @ipadd NOT LIKE '%.%'
                BEGIN
                    -- IPv6: hex digits and colons only, no ":::", at most one "::".
                    IF @ipadd NOT LIKE '%[^0-9A-Fa-f:]%'
                       AND @ipadd NOT LIKE '%:::%'
                    BEGIN
                        SET @DblColonCount = (LEN(@ipadd) - LEN(REPLACE(@ipadd, '::', ''))) / 2;
                        IF @DblColonCount = 1
                        BEGIN
                            -- Compressed form: validate the text either side of "::".
                            SET @V6Pos   = CHARINDEX('::', @ipadd);
                            SET @V6Left  = LEFT(@ipadd, @V6Pos - 1);
                            SET @V6Right = SUBSTRING(@ipadd, @V6Pos + 2, LEN(@ipadd));
                            IF @V6Left  NOT LIKE ':%'
                               AND @V6Left  NOT LIKE '%:'
                               AND @V6Right NOT LIKE ':%'
                               AND @V6Right NOT LIKE '%:'
                               AND (
                                      (SELECT COUNT(*) FROM STRING_SPLIT(@V6Left,  ':') AS s WHERE s.value <> '')
                                    + (SELECT COUNT(*) FROM STRING_SPLIT(@V6Right, ':') AS s WHERE s.value <> '')
                                   ) <= 7
                               AND NOT EXISTS (
                                       SELECT 1
                                       FROM   STRING_SPLIT(@V6Left, ':') AS s
                                       WHERE  s.value <> ''
                                         AND (LEN(s.value) > 4 OR s.value LIKE '%[^0-9A-Fa-f]%')
                                   )
                               AND NOT EXISTS (
                                       SELECT 1
                                       FROM   STRING_SPLIT(@V6Right, ':') AS s
                                       WHERE  s.value <> ''
                                         AND (LEN(s.value) > 4 OR s.value LIKE '%[^0-9A-Fa-f]%')
                                   )
                            BEGIN
                                SET @IsValidIp = 1;
                            END
                        END
                        ELSE IF @DblColonCount = 0
                        BEGIN
                            -- Full form: exactly 8 groups of 1-4 hex characters.
                            IF @ipadd NOT LIKE ':%'
                               AND @ipadd NOT LIKE '%:'
                               AND (SELECT COUNT(*) FROM STRING_SPLIT(@ipadd, ':')) = 8
                               AND NOT EXISTS (
                                       SELECT 1
                                       FROM   STRING_SPLIT(@ipadd, ':') AS s
                                       WHERE  LEN(s.value) = 0
                                          OR  LEN(s.value) > 4
                                          OR  s.value LIKE '%[^0-9A-Fa-f]%'
                                   )
                            BEGIN
                                SET @IsValidIp = 1;
                            END
                        END
                        -- @DblColonCount > 1 stays invalid: only one "::" is legal.
                    END
                END
            END
            IF @IsValidIp = 0
            BEGIN
                SET @HttpStatus = 400;
                SET @ErrorCode  = 'INVALID_IP_ADDRESS';
                SET @ErrorField = 'ipadd';
                SET @Message    = N'Request declined. Invalid IP address.';
            END
        END
        -----------------------------------------------------------------------
        -- 3. Validate the session token
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT @VendorId    = v.VendorId,
                   @SocietyId   = v.SocId,
                   @FnErrorCode = v.ErrorCode,
                   @FnErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateVendorSession(@session_token, @PassPhrase, @Now) AS v;
            IF ISNULL(@FnErrorCode, 0) <> 200
            BEGIN
                SET @HttpStatus = CASE WHEN @FnErrorCode = 403 THEN 403 ELSE 401 END;
                SET @ErrorCode  = CASE WHEN @HttpStatus  = 403 THEN 'FORBIDDEN' ELSE 'UNAUTHORIZED' END;
                SET @ErrorField = 'session_token';
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
            END
        END
        -----------------------------------------------------------------------
        -- 4. Confirm the society is active
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
           AND NOT EXISTS (
                   SELECT 1
                   FROM   dbo.Niv_Society_Registrations
                   WHERE  soc_id   = @SocietyId
                     AND  isactive = 'A'
               )
        BEGIN
            SET @HttpStatus = 403;
            SET @ErrorCode  = 'INVALID_SOCIETY_DETAILS';
            SET @ErrorField = NULL;
            SET @Message    = N'Invalid society.';
        END
        -----------------------------------------------------------------------
        -- 5. Confirm the MPIN
        -- The MPIN is stored with EncryptByPassPhrase from TEXT (e.g. '0124'),
        -- so the decrypted bytes are converted to VARCHAR and compared with the
        -- 4-digit string supplied by the caller. The vendor filter is applied
        -- first so only that vendor's rows are decrypted.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
           AND NOT EXISTS (
                   SELECT 1
                   FROM   dbo.NIV_Vendor_MPIN_Details
                   WHERE  vendorid = @VendorId
                     AND  isactive = 'A'
                     AND  TRY_CONVERT(VARCHAR(20), DECRYPTBYPASSPHRASE(@PassPhrase, mpin)) = @vendormpin
               )
        BEGIN
            SET @HttpStatus = 401;
            SET @ErrorCode  = 'INVALID_MPIN';
            SET @ErrorField = NULL;
            SET @Message    = N'Invalid MPIN.';
        END
        -----------------------------------------------------------------------
        -- 6. Success path: issue a new refresh token and extend the session
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SET @PlainRefreshToken     = CONCAT(@VendorId, '_refresh_', CONVERT(VARCHAR(64), CRYPT_GEN_RANDOM(32), 2));
            SET @EncryptedRefreshToken = EncryptByPassPhrase(@PassPhrase, @PlainRefreshToken);
            SET @ExpiresOn             = DATEADD(DAY, @SessionDays, @Now);
            BEGIN TRAN;
                UPDATE dbo.NIV_Vendor_Sessions WITH (ROWLOCK)
                SET    refresh_token   = @EncryptedRefreshToken,
                       device_info     = @dinfo,
                       ipaddress       = @ipadd,
                       lastactivity_On = @Now,
                       expires_on      = @ExpiresOn
                WHERE  Vendorid = @VendorId
                  AND  soc_id   = @SocietyId
                  AND  isactive = 'A';
                SET @RowsAffected = @@ROWCOUNT;   -- capture immediately after the UPDATE
                IF @RowsAffected = 0
                BEGIN
                    -- No pending session to update: nothing was changed.
                    ROLLBACK TRAN;
                    SET @HttpStatus = 401;
                    SET @ErrorCode  = 'SESSION_NOT_FOUND';
                    SET @ErrorField = 'session_token';
                    SET @Message    = N'Session not found. Please log in again.';
                END
                ELSE
                BEGIN
                    COMMIT TRAN;
                    SET @HttpStatus = 200;
                    SET @Message    = N'MPIN verified successfully.';
                    SET @DataJson = (
                        SELECT @PlainRefreshToken                       AS refresh_token,
                               CONVERT(VARCHAR(30), @ExpiresOn, 126)    AS expires_on
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                    );
                END
        END
    END TRY
    BEGIN CATCH
        -- Undo any open transaction first so the error log insert is not rolled back.
        IF @@TRANCOUNT > 0
            ROLLBACK TRAN;
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        -- Log the error. A failure while logging must never hide the original error.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@TraceId, @ProcName,      @ErrNumber,   @ErrMessage,   @ErrLine,   GETDATE());
        END TRY
        BEGIN CATCH
            -- Intentionally ignored: logging is best effort.
            SET @ErrNumber = @ErrNumber;
        END CATCH
        -- Generic message only: internal error details are never sent to the client.
        SET @HttpStatus = 500;
        SET @ErrorCode  = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField = NULL;
        SET @Message    = N'An unexpected error occurred. Please try again later.';
        SET @DataJson   = NULL;
    END CATCH
    ---------------------------------------------------------------------------
    -- Build the JSON response
    ---------------------------------------------------------------------------
    IF @HttpStatus NOT BETWEEN 200 AND 299
    BEGIN
        SET @ErrorJson = (
            SELECT @ErrorCode  AS code,
                   @ErrorField AS field,
                   @Message    AS message
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    SET @ResponseJson = (
        SELECT CAST(CASE WHEN @HttpStatus BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS success,
               @HttpStatus                                                              AS [status],
               @Message                                                                 AS [message],
               JSON_QUERY(@DataJson)                                                    AS [data],
               JSON_QUERY(@ErrorJson)                                                   AS [error],
               @TraceId                                                                 AS [meta.trace_id],
               CONVERT(VARCHAR(30), @Now, 126)                                          AS [meta.timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @HttpStatus   AS http_status,
           @ResponseJson AS response;
END
GO
