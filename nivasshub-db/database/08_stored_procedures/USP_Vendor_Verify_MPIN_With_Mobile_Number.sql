/****** Object:  StoredProcedure [dbo].[USP_Vendor_Verify_MPIN_With_Mobile_Number]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 05-Nov-2026
-- Modified:    Venkata Ramana - 05-Nov-2026
-- Modified:    
-- Description: Verifies a vendor's MPIN using the registered mobile number and
--              country code. On success the vendor's session is activated and a
--              new refresh token is issued:
--                - a pending session is promoted to active, otherwise
--                - an existing active session is rotated (new refresh token), otherwise
--                - a new active session is created.
--
--              Validation order:
--                1. Mandatory inputs (mobile, country code, MPIN, IP, device)
--                2. Country code / mobile number format and length
--                3. IP address format (IPv4 / IPv6)
--                4. Vendor exists, society active, contract valid
--                5. Staff profile active
--                6. Vendor KYC not pending
--                7. MPIN matches
--                8. Session activation / rotation (inside a transaction)
--
-- Parameters:
--    @vendormnumber  VARCHAR(20)   Vendor mobile number (digits only)
--    @contcode       VARCHAR(10)   Country calling code
--    @vendormpin     VARCHAR(10)   4-character MPIN entered by the vendor
--    @ipadd          VARCHAR(100)  Client IP address (IPv4 or IPv6)
--    @dinfo          VARCHAR(100)  Client device information
--
-- Returns:     Single row, single column [response] containing JSON:
--    {
--      "success"     : true | false,
--      "status_code" : 200 | 400 | 401 | 403 | 404 | 422 | 500,
--      "message"     : "Human readable message",
--      "error"       : { "code": "MACHINE_READABLE_CODE", "field": "field_name" },
--      "data"        : { "refresh_token": "...", "expires_on": "..." },
--      "trace_id"    : "GUID (matches Niv_Error_Log.trace_id for 500 errors)",
--      "timestamp"   : "UTC ISO-8601"
--    }
--
--    HTTP status codes used:
--      200 OK                    MPIN verified, session activated, tokens rotated
--      400 Bad Request           Mandatory field missing / malformed MPIN
--      401 Unauthorized          Invalid MPIN
--      403 Forbidden             Society inactive, contract expired/blocked,
--                                profile pending, KYC pending
--      404 Not Found             Vendor not found
--      422 Unprocessable Entity  Invalid country code / mobile number / IP address
--      500 Internal Server Error Unexpected database error (logged in Niv_Error_Log)
--
-- Change log:
--    05-Nov-2026  Venkata Ramana
--      - Fixed: undeclared variable @uname (replaced by @vendormnumber)
--      - Fixed: undeclared @RowsAffected, @HttpStatus, @ErrorField
--      - Fixed: leftover template line "SELECT <@Param1, sysname, @p1>..." removed
--      - Fixed: invalid MPIN returned the KYC-pending status code; now 401
--      - Fixed: MPIN placeholder ('N.A.') could be used to log in; now rejected
--      - Fixed: @vendormpin was CHAR(4), so longer input was silently truncated
--               and the length check could never fail; now VARCHAR(10)
--      - Fixed: session update never changed isactive, so the session stayed
--               pending after a successful login; it is now set to 'A'
--      - Fixed: session block checked only for an ACTIVE session, so a vendor
--               with a pending session got a duplicate row inserted and the
--               pending row was left behind; the pending session is now
--               promoted first, then an active one rotated, else a new one inserted
--      - Fixed: an existing active session with no pending one caused the
--               UPDATE to affect 0 rows (wrongly reported as "session not found")
--      - Fixed: new session expired after 1 day while the response reported
--               a 10 day expiry; both now use @ExpiresOn
--      - Fixed: race condition on session check (NOLOCK + separate insert);
--               now uses UPDLOCK/HOLDLOCK inside the transaction
--      - Fixed: hard-coded 'KTS' in the MPIN check; now uses @PassPhrase
--      - Fixed: NOLOCK removed from security-critical lookups (vendor, MPIN,
--               staff, KYC, society, session); kept only on static country master
--      - Replaced non-standard HTTP codes (203, 208, 412, 423, 428, 402)
--        with plain codes (400, 401, 403, 404, 422, 500)
--      - Added TRY...CATCH, SET XACT_ABORT ON, explicit BEGIN/COMMIT/ROLLBACK
--      - Added error logging to dbo.Niv_Error_Log in the CATCH block
--      - Response is now a standard JSON envelope (success, status_code, message,
--        error, data, trace_id, timestamp); SQL error text is never exposed
--      - Removed unused variables (OTP, tokens, MPIN id, session state, etc.)
--      - Corrected spelling ("charecters" -> "characters"), normalized naming,
--        casing, schema qualification (dbo.) and indentation
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Vendor_Verify_MPIN_With_Mobile_Number]
    @vendormnumber VARCHAR(20),
    @contcode      VARCHAR(10),
    @vendormpin    VARCHAR(10),
    @ipadd         VARCHAR(100),
    @dinfo         VARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;      -- Any runtime error dooms the transaction so CATCH can roll back safely
    ---------------------------------------------------------------------------
    -- Response variables
    ---------------------------------------------------------------------------
    DECLARE @TraceId    UNIQUEIDENTIFIER = NEWID();   -- Correlates the response with Niv_Error_Log
    DECLARE @StatusCode INT              = NULL;      -- NULL = no error / outcome yet
    DECLARE @ErrorCode  VARCHAR(50)      = NULL;      -- Machine readable error identifier
    DECLARE @ErrorField VARCHAR(50)      = NULL;      -- Input field that caused the error
    DECLARE @Message    NVARCHAR(500)    = NULL;      -- Human readable message
    DECLARE @DataJson   NVARCHAR(MAX)    = NULL;      -- Payload for successful responses
    DECLARE @Response   NVARCHAR(MAX)    = NULL;      -- Final JSON envelope
    ---------------------------------------------------------------------------
    -- HTTP status code map (change the numbers here only)
    ---------------------------------------------------------------------------
    DECLARE @HttpOk            INT = 200;   -- MPIN verified, session activated
    DECLARE @HttpBadRequest    INT = 400;   -- Mandatory field missing / malformed
    DECLARE @HttpUnauthorized  INT = 401;   -- Invalid MPIN
    DECLARE @HttpForbidden     INT = 403;   -- Not permitted (society, contract, profile, KYC)
    DECLARE @HttpNotFound      INT = 404;   -- Vendor not found
    DECLARE @HttpInvalidInput  INT = 422;   -- Invalid country code / mobile number / IP
    DECLARE @HttpInternalError INT = 500;   -- Unexpected database error
    ---------------------------------------------------------------------------
    -- Security
    -- NOTE: Hard-coded pass phrase kept for backward compatibility with existing
    --       encrypted data. Move to a certificate / symmetric key / Azure Key
    --       Vault when possible.
    ---------------------------------------------------------------------------
    DECLARE @PassPhrase      VARCHAR(100) = 'KTS';
    DECLARE @MpinPlaceholder VARCHAR(10)  = 'N.A.';   -- Stored in mpin until the vendor creates a real MPIN
    ---------------------------------------------------------------------------
    -- Country / mobile validation
    ---------------------------------------------------------------------------
    DECLARE @MobileMinLen INT;
    DECLARE @MobileMaxLen INT;
    ---------------------------------------------------------------------------
    -- IP validation
    ---------------------------------------------------------------------------
    DECLARE @IsValidIp     BIT           = 0;
    DECLARE @ColonCount    INT           = 0;
    DECLARE @DblColonCount INT;
    DECLARE @V6Left        VARCHAR(500);
    DECLARE @V6Right       VARCHAR(500);
    DECLARE @V6Pos         INT;
    ---------------------------------------------------------------------------
    -- Vendor details
    ---------------------------------------------------------------------------
    DECLARE @VendorId       BIGINT      = 0;
    DECLARE @SocietyId      BIGINT      = 0;
    DECLARE @ContractStatus VARCHAR(10) = NULL;
    DECLARE @ContractEnd    DATETIME    = NULL;
    DECLARE @StaffStatus    VARCHAR(10) = NULL;   -- Niv_Staff_Details.status ('A' active, 'P' pending)
    ---------------------------------------------------------------------------
    -- Session
    ---------------------------------------------------------------------------
    DECLARE @Now                   DATETIME       = GETDATE();
    DECLARE @SessionDays           INT            = 10;   -- Session validity in days
    DECLARE @ExpiresOn             DATETIME;
    DECLARE @PlainRefreshToken     VARCHAR(500);
    DECLARE @EncryptedRefreshToken VARBINARY(MAX);
    DECLARE @RowsAffected          INT            = 0;
    BEGIN TRY
        -----------------------------------------------------------------------
        -- 1. Normalize inputs (trim, NULL -> empty string)
        -----------------------------------------------------------------------
        SET @vendormnumber = LTRIM(RTRIM(ISNULL(@vendormnumber, '')));
        SET @contcode      = LTRIM(RTRIM(ISNULL(@contcode,      '')));
        SET @vendormpin    = LTRIM(RTRIM(ISNULL(@vendormpin,    '')));
        SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd,         '')));
        SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo,         '')));
        -----------------------------------------------------------------------
        -- 2. Mandatory field validation
        -----------------------------------------------------------------------
        IF @vendormnumber = ''
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'mobile_number';
            SET @Message    = N'Please enter your mobile number.';
        END
        ELSE IF @contcode = ''
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'country_code';
            SET @Message    = N'Please enter the country code.';
        END
        ELSE IF LEN(@vendormpin) <> 4
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'mpin';
            SET @Message    = N'MPIN should be 4 characters.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'ip_address';
            SET @Message    = N'Process declined. IP address is required.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'device_info';
            SET @Message    = N'Process declined. Device information is required.';
        END
        -----------------------------------------------------------------------
        -- 3. Country code and mobile number validation
        -----------------------------------------------------------------------
        IF @StatusCode IS NULL
        BEGIN
            SELECT
                @MobileMinLen = MobileMinLength,
                @MobileMaxLen = MobileMaxLength
            FROM dbo.Niv_Country_List WITH (NOLOCK)      -- Static master data: dirty read is acceptable
            WHERE country_calling_code = @contcode
              AND status               = 'A';
            IF @MobileMinLen IS NULL OR @MobileMaxLen IS NULL
            BEGIN
                SET @StatusCode = @HttpInvalidInput;
                SET @ErrorCode  = 'INVALID_COUNTRY_CODE';
                SET @ErrorField = 'country_code';
                SET @Message    = N'Please enter a valid country code.';
            END
            ELSE IF @vendormnumber LIKE '%[^0-9]%'       -- digits only
                 OR LEN(@vendormnumber) NOT BETWEEN @MobileMinLen AND @MobileMaxLen
            BEGIN
                SET @StatusCode = @HttpInvalidInput;
                SET @ErrorCode  = 'INVALID_MOBILE_NUMBER';
                SET @ErrorField = 'mobile_number';
                SET @Message    = N'Please enter a valid mobile number.';
            END
        END
        -----------------------------------------------------------------------
        -- 4. IP address validation (IPv4 / IPv6)
        -----------------------------------------------------------------------
        IF @StatusCode IS NULL
        BEGIN
            SET @ColonCount = LEN(@ipadd) - LEN(REPLACE(@ipadd, ':', ''));
            -- Longest valid textual IPv6 is 45 characters; anything longer is invalid
            IF LEN(@ipadd) <= 45
            BEGIN
                IF @ipadd LIKE '%.%' AND @ColonCount = 0
                BEGIN
                    -- Candidate IPv4: exactly 4 octets, each 0-255, no leading zeros
                    IF @ipadd LIKE '[0-9]%.[0-9]%.[0-9]%.[0-9]%'
                       AND (LEN(@ipadd) - LEN(REPLACE(@ipadd, '.', ''))) = 3
                       AND @ipadd NOT LIKE '%[^0-9.]%'
                       AND @ipadd NOT LIKE '%..%'
                       AND @ipadd NOT LIKE '.%'
                       AND @ipadd NOT LIKE '%.'
                       AND NOT EXISTS (
                               SELECT 1
                               FROM STRING_SPLIT(@ipadd, '.') s
                               WHERE LEN(s.value) = 0
                                  OR LEN(s.value) > 3
                                  OR TRY_CAST(s.value AS INT) IS NULL
                                  OR TRY_CAST(s.value AS INT) > 255
                                  OR (LEN(s.value) > 1 AND LEFT(s.value, 1) = '0')
                           )
                    BEGIN
                        SET @IsValidIp = 1;
                    END
                END
                ELSE IF @ColonCount >= 2 AND @ipadd NOT LIKE '%.%'
                BEGIN
                    -- Candidate IPv6: hex digits and colons only, at most one "::",
                    -- each group 1-4 hex characters, 8 groups when uncompressed or
                    -- at most 7 explicit groups when compressed
                    IF @ipadd NOT LIKE '%[^0-9A-Fa-f:]%'
                       AND @ipadd NOT LIKE '%:::%'
                    BEGIN
                        SET @DblColonCount = (LEN(@ipadd) - LEN(REPLACE(@ipadd, '::', ''))) / 2;
                        IF @DblColonCount = 1
                        BEGIN
                            -- Compressed form: split around "::" and validate both halves
                            SET @V6Pos   = CHARINDEX('::', @ipadd);
                            SET @V6Left  = LEFT(@ipadd, @V6Pos - 1);
                            SET @V6Right = SUBSTRING(@ipadd, @V6Pos + 2, LEN(@ipadd));
                            IF @V6Left  NOT LIKE '%:'
                               AND @V6Right NOT LIKE ':%'
                               AND (
                                      ISNULL((SELECT COUNT(*) FROM STRING_SPLIT(@V6Left,  ':') s WHERE s.value <> ''), 0)
                                    + ISNULL((SELECT COUNT(*) FROM STRING_SPLIT(@V6Right, ':') s WHERE s.value <> ''), 0)
                                   ) <= 7
                               AND NOT EXISTS (
                                       SELECT 1
                                       FROM STRING_SPLIT(@V6Left, ':') s
                                       WHERE s.value <> ''
                                         AND (LEN(s.value) > 4 OR s.value LIKE '%[^0-9A-Fa-f]%')
                                   )
                               AND NOT EXISTS (
                                       SELECT 1
                                       FROM STRING_SPLIT(@V6Right, ':') s
                                       WHERE s.value <> ''
                                         AND (LEN(s.value) > 4 OR s.value LIKE '%[^0-9A-Fa-f]%')
                                   )
                            BEGIN
                                SET @IsValidIp = 1;
                            END
                        END
                        ELSE IF @DblColonCount = 0
                        BEGIN
                            -- Full form: exactly 8 groups of 1-4 hex characters
                            IF @ipadd NOT LIKE ':%'
                               AND @ipadd NOT LIKE '%:'
                               AND (SELECT COUNT(*) FROM STRING_SPLIT(@ipadd, ':')) = 8
                               AND NOT EXISTS (
                                       SELECT 1
                                       FROM STRING_SPLIT(@ipadd, ':') s
                                       WHERE LEN(s.value) = 0
                                          OR LEN(s.value) > 4
                                          OR s.value LIKE '%[^0-9A-Fa-f]%'
                                   )
                            BEGIN
                                SET @IsValidIp = 1;
                            END
                        END
                        -- @DblColonCount > 1 stays invalid: more than one "::" is not legal IPv6
                    END
                END
            END
            IF @IsValidIp = 0
            BEGIN
                SET @StatusCode = @HttpInvalidInput;
                SET @ErrorCode  = 'INVALID_IP_ADDRESS';
                SET @ErrorField = 'ip_address';
                SET @Message    = N'Request declined. Invalid IP address.';
            END
        END
        -----------------------------------------------------------------------
        -- 5. Vendor, society and contract checks
        -----------------------------------------------------------------------
        IF @StatusCode IS NULL
        BEGIN
            SELECT TOP (1)
                @VendorId       = v.vendor_id,
                @SocietyId      = v.society_id,
                @ContractEnd    = v.contract_end,
                @ContractStatus = v.contract_status
            FROM dbo.Niv_Vendor v
            WHERE CONVERT(VARCHAR(50), DECRYPTBYPASSPHRASE(@PassPhrase, v.phone)) = @vendormnumber
              AND v.cont_code = @contcode
            ORDER BY v.vendor_id;       -- Deterministic if duplicates exist (add a UNIQUE index to prevent this)
            IF @VendorId = 0
            BEGIN
                SET @StatusCode = @HttpNotFound;
                SET @ErrorCode  = 'VENDOR_NOT_FOUND';
                SET @Message    = N'Vendor not found.';
            END
            ELSE IF NOT EXISTS (
                        SELECT 1
                        FROM dbo.Niv_Society_Registrations
                        WHERE soc_id   = @SocietyId
                          AND isactive = 'A'
                    )
            BEGIN
                SET @StatusCode = @HttpForbidden;
                SET @ErrorCode  = 'SOCIETY_INACTIVE';
                SET @Message    = N'Vendor society is not in active state.';
            END
            ELSE IF @ContractEnd IS NOT NULL AND @ContractEnd < @Now
            BEGIN
                SET @StatusCode = @HttpForbidden;
                SET @ErrorCode  = 'CONTRACT_EXPIRED';
                SET @Message    = N'Vendor contract has expired.';
            END
            ELSE IF @ContractStatus = 'N'
            BEGIN
                SET @StatusCode = @HttpForbidden;
                SET @ErrorCode  = 'ACTION_NOT_ALLOWED';
                SET @Message    = N'This action is not allowed for this vendor.';
            END
        END
        -----------------------------------------------------------------------
        -- 6. Staff profile status
        -----------------------------------------------------------------------
        IF @StatusCode IS NULL
        BEGIN
            SELECT TOP (1)
                @StaffStatus = status
            FROM dbo.Niv_Staff_Details
            WHERE vendor_id  = @VendorId
              AND soc_id     = @SocietyId
              AND staff_type = 'G'
            ORDER BY CASE WHEN status = 'A' THEN 0 ELSE 1 END;   -- An active row wins if several exist
            IF @StaffStatus IS NULL
            BEGIN
                SET @StatusCode = @HttpForbidden;
                SET @ErrorCode  = 'ACTION_NOT_ALLOWED';
                SET @Message    = N'This action is not allowed for this vendor.';
            END
            ELSE IF @StaffStatus = 'P'
            BEGIN
                SET @StatusCode = @HttpForbidden;
                SET @ErrorCode  = 'PROFILE_PENDING';
                SET @Message    = N'Your profile is pending approval. Please try again after it is activated.';
            END
            ELSE IF @StaffStatus <> 'A'
            BEGIN
                SET @StatusCode = @HttpForbidden;
                SET @ErrorCode  = 'ACTION_NOT_ALLOWED';
                SET @Message    = N'This action is not allowed for this vendor.';
            END
        END
        -----------------------------------------------------------------------
        -- 7. Vendor KYC must not be pending
        -----------------------------------------------------------------------
        IF @StatusCode IS NULL
           AND EXISTS (
                   SELECT 1
                   FROM dbo.NIV_Vendor_KYC_Documents
                   WHERE vendorid  = @VendorId
                     AND soc_id    = @SocietyId
                     AND status    = 'P'
                     AND is_active = 'N'
               )
        BEGIN
            SET @StatusCode = @HttpForbidden;
            SET @ErrorCode  = 'KYC_PENDING';
            SET @Message    = N'Your KYC is pending approval. Please try again after it is approved.';
        END
        -----------------------------------------------------------------------
        -- 8. MPIN verification
        --    The placeholder value is rejected so that a vendor who has not yet
        --    created an MPIN can never log in by typing the placeholder.
        -----------------------------------------------------------------------
        IF @StatusCode IS NULL
           AND (
                   @vendormpin = @MpinPlaceholder
                OR NOT EXISTS (
                       SELECT 1
                       FROM dbo.NIV_Vendor_MPIN_Details
                       WHERE vendorid = @VendorId
                         AND isactive = 'A'
                         AND CONVERT(VARCHAR(10), DECRYPTBYPASSPHRASE(@PassPhrase, mpin)) = @vendormpin
                   )
               )
        BEGIN
            SET @StatusCode = @HttpUnauthorized;
            SET @ErrorCode  = 'INVALID_MPIN';
            SET @ErrorField = 'mpin';
            SET @Message    = N'Invalid MPIN.';
        END
        -----------------------------------------------------------------------
        -- 9. Rotate the refresh token and activate the session
        --    Priority: promote pending -> rotate active -> insert new.
        --    Everything runs in one transaction; locks are held until COMMIT so
        --    two simultaneous logins cannot create duplicate sessions.
        -----------------------------------------------------------------------
        IF @StatusCode IS NULL
        BEGIN
            SET @PlainRefreshToken     = CONCAT(@VendorId, '_refresh_', CONVERT(VARCHAR(64), CRYPT_GEN_RANDOM(32), 2));
            SET @EncryptedRefreshToken = ENCRYPTBYPASSPHRASE(@PassPhrase, @PlainRefreshToken);
            SET @ExpiresOn             = DATEADD(DAY, @SessionDays, @Now);
            BEGIN TRAN;
                -- 9a. Promote the pending session to active
                UPDATE dbo.NIV_Vendor_Sessions WITH (ROWLOCK)
                SET    refresh_token   = @EncryptedRefreshToken,
                       device_info     = @dinfo,
                       ipaddress       = @ipadd,
                       lastactivity_On = @Now,
                       expires_on      = @ExpiresOn,
                       isactive        = 'A'             -- Login complete: pending -> active
                WHERE  Vendorid = @VendorId
                  AND  soc_id   = @SocietyId
                  AND  isactive = 'P';
                SET @RowsAffected = @@ROWCOUNT;           -- Capture immediately after the UPDATE
                -- 9b. No pending session: rotate the token of the existing active session
                IF @RowsAffected = 0
                BEGIN
                    UPDATE dbo.NIV_Vendor_Sessions WITH (ROWLOCK)
                    SET    refresh_token   = @EncryptedRefreshToken,
                           device_info     = @dinfo,
                           ipaddress       = @ipadd,
                           lastactivity_On = @Now,
                           expires_on      = @ExpiresOn
                    WHERE  Vendorid = @VendorId
                      AND  soc_id   = @SocietyId
                      AND  isactive = 'A';
                    SET @RowsAffected = @@ROWCOUNT;
                END
                -- 9c. No pending or active session: create a new active session
                IF @RowsAffected = 0
                BEGIN
                    INSERT INTO dbo.NIV_Vendor_Sessions
                    (
                        Vendorid,
                        soc_id,
                        session_token,
                        refresh_token,
                        device_info,
                        ipaddress,
                        country_code,
                        login_method,
                        created_on,
                        lastactivity_On,
                        expires_on,
                        isactive,
                        revoked_on
                    )
                    SELECT
                        @VendorId,
                        @SocietyId,
                        @EncryptedRefreshToken,
                        @EncryptedRefreshToken,
                        @dinfo,
                        @ipadd,
                        @contcode,
                        'M',                              -- Login method: MPIN
                        @Now,
                        @Now,
                        @ExpiresOn,
                        'A',
                        CAST(0 AS DATETIME)
                    WHERE NOT EXISTS (                    -- Guard against a concurrent insert
                              SELECT 1
                              FROM dbo.NIV_Vendor_Sessions WITH (UPDLOCK, HOLDLOCK)
                              WHERE Vendorid = @VendorId
                                AND isactive IN ('A', 'P')
                          );
                    SET @RowsAffected = @@ROWCOUNT;
                END
            IF @RowsAffected = 0
            BEGIN
                -- A concurrent login created the session first: nothing was changed
                ROLLBACK TRAN;
                SET @StatusCode = @HttpUnauthorized;
                SET @ErrorCode  = 'SESSION_NOT_FOUND';
                SET @ErrorField = 'session';
                SET @Message    = N'Unable to start the session. Please log in again.';
            END
            ELSE
            BEGIN
                COMMIT TRAN;
                SET @StatusCode = @HttpOk;
                SET @Message    = N'Login successful.';
                SET @DataJson   = (
                    SELECT @PlainRefreshToken                    AS refresh_token,
                           CONVERT(VARCHAR(30), @ExpiresOn, 126) AS expires_on
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                );
            END
        END
    END TRY
    BEGIN CATCH
        -----------------------------------------------------------------------
        -- Unexpected error: roll back, log, and return a generic 500
        -----------------------------------------------------------------------
        IF XACT_STATE() <> 0
        BEGIN
            ROLLBACK TRAN;
        END
        -- Capture error details before any other statement resets them
        DECLARE @ErrNumber    INT            = ERROR_NUMBER();
        DECLARE @ErrMessage   NVARCHAR(4000) = LEFT(ERROR_MESSAGE(), 4000);
        DECLARE @ErrLine      INT            = ERROR_LINE();
        DECLARE @ErrProcedure NVARCHAR(200)  = LEFT(
                                                   COALESCE(ERROR_PROCEDURE(),
                                                            OBJECT_NAME(@@PROCID),
                                                            N'USP_Vendor_Verify_MPIN_With_Mobile_Number'),
                                                   200);
        -- Logging must never break the response, so it has its own TRY...CATCH
        BEGIN TRY
            BEGIN TRAN;
                INSERT INTO dbo.Niv_Error_Log
                (
                    trace_id,
                    procedure_name,
                    error_number,
                    error_message,
                    error_line,
                    created_on
                )
                VALUES
                (
                    @TraceId,
                    @ErrProcedure,
                    @ErrNumber,
                    @ErrMessage,
                    @ErrLine,
                    GETDATE()
                );
            COMMIT TRAN;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0
            BEGIN
                ROLLBACK TRAN;
            END
        END CATCH
        SET @StatusCode = @HttpInternalError;
        SET @ErrorCode  = 'INTERNAL_ERROR';
        SET @ErrorField = NULL;
        SET @DataJson   = NULL;
        SET @Message    = N'An unexpected error occurred. Please try again later.';   -- SQL error text is never exposed
    END CATCH
    ---------------------------------------------------------------------------
    -- Build the JSON response (single exit point)
    ---------------------------------------------------------------------------
    SET @Response = (
        SELECT
            CAST(CASE WHEN @StatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS [success],
            @StatusCode                                                              AS [status_code],
            @Message                                                                 AS [message],
            @ErrorCode                                                               AS [error.code],
            @ErrorField                                                              AS [error.field],
            JSON_QUERY(@DataJson)                                                    AS [data],
            CONVERT(VARCHAR(36), @TraceId)                                           AS [trace_id],
            CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127)                              AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @Response AS response;
END
GO
