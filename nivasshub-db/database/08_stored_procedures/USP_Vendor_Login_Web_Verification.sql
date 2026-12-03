/****** Object:  StoredProcedure [dbo].[USP_Vendor_Login_Web_Verification]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-11-06
-- Modified:    2026-11-06 - Venkata Ramana
-- Modified:
-- Description: Verifies the OTP entered by a guard/vendor during web login.
--              The caller presents the session token issued at the previous login
--              step plus the OTP received on the registered mobile number.
--              On success the refresh token is rotated and the session is refreshed.
--
--              Flow:
--                1. Validate input parameters (HTTP 400)
--                2. Validate the IP address, IPv4 / IPv6 (HTTP 400)
--                3. Resolve vendor and society from the active web session (HTTP 401)
--                4. Society must be active (HTTP 403)
--                5. Vendor / KYC / staff eligibility (HTTP 403)
--                6. Evaluate the latest OTP record
--                   (404 not found, 409 already verified, 429 attempts exceeded,
--                    410 expired -> new OTP issued, 422 wrong OTP, 200 verified)
--                7. Build the JSON response once, at the end
--
--              Any unexpected error is rolled back, written to dbo.Niv_Error_Log
--              (trace_id = requestId returned to the client) and returned as HTTP 500
--              without exposing internal details.
--
-- Returns:     A single-row, single-column result set named [Response] holding JSON:
--              {
--                "success"    : true | false,
--                "statusCode" : 200,
--                "message"    : "Human readable message",
--                "data"       : { ... } | null,
--                "error"      : { "code": "MACHINE_CODE", "field": "param" | null } | null,
--                "requestId"  : "GUID (matches Niv_Error_Log.trace_id)",
--                "timestamp"  : "2026-11-06T10:15:30.1234567Z"
--              }
--
--              HTTP status codes used:
--                200 OK                      OTP verified, refresh token rotated
--                400 Bad Request             Missing / invalid input
--                401 Unauthorized            Session invalid or expired
--                403 Forbidden               Society / vendor / KYC / staff not active
--                404 Not Found               No OTP issued for this vendor
--                409 Conflict                OTP already verified
--                410 Gone                    OTP expired (a new OTP is sent)
--                422 Unprocessable Entity    Wrong OTP value
--                429 Too Many Requests       OTP attempts exceeded / OTP generation refused
--                500 Internal Server Error   Unexpected failure (logged)
--
-- Change log:
--   06-Nov-2026  1. Script was incomplete (unbalanced BEGIN/END, no COMMIT, no CATCH,
--                   leftover template line "SELECT <@Param1, sysname, @p1> ..."). Completed.
--                2. Added TRY...CATCH with BEGIN / COMMIT / ROLLBACK TRANSACTION and
--                   SET XACT_ABORT ON.
--                3. CATCH block now writes to dbo.Niv_Error_Log (trace_id = requestId).
--                4. Response normalised to one JSON envelope (success, statusCode, message,
--                   data, error, requestId, timestamp), built once at the end.
--                5. HTTP 423 replaced by the standard 429 for OTP attempt lock-out.
--                6. Qualified the ambiguous column login_method with the table alias.
--                7. Made the session lookup deterministic (ORDER BY lastactivity_On DESC).
--                8. Magic literal 'W' moved to the constant @LoginMethodWeb.
--                9. Staff-not-active now returns its own message (was a duplicate of the
--                   vendor message).
--               10. Removed unused variables (@ErrSeverity, @ErrState) and duplicate comments.
--               11. Standardised indentation, casing, naming and spelling.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Vendor_Login_Web_Verification]
    @session_token VARCHAR(MAX),
    @ipadd         VARCHAR(500),
    @dinfo         VARCHAR(500),
    @otp           VARCHAR(20)
AS
BEGIN
    -- NOCOUNT stops row-count messages from interfering with the result set.
    -- XACT_ABORT guarantees the transaction is doomed (and rolled back) on any run-time error.
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    ---------------------------------------------------------------------------
    -- 1. Constants / configuration
    ---------------------------------------------------------------------------
    DECLARE @PassPhrase              VARCHAR(100) = 'KTS';   -- Hard-coded secret, move to a secure store (see note S1)
    DECLARE @OtpType                 VARCHAR(50)  = 'GL';    -- OTP type: guard login
    DECLARE @OtpIdentifier           VARCHAR(500) = 'M';     -- OTP channel: mobile
    DECLARE @OtpTtlSeconds           INT          = 3000;    -- Validity of regenerated OTPs (50 minutes, confirm with business, note S2)
    DECLARE @MaxOtpAttempts          INT          = 3;       -- Locked when attempts > this value
    DECLARE @SessionDays             INT          = 10;      -- Session validity in days
    DECLARE @LoginMethodWeb          CHAR(1)      = 'W';     -- NIV_Vendor_Sessions.login_method = web
    DECLARE @SessionActiveFlag       CHAR(1)      = 'P';     -- NIV_Vendor_Sessions.isactive
    DECLARE @MpinActiveFlag          CHAR(1)      = 'P';     -- NIV_Vendor_MPIN_Details.isactive
    DECLARE @SocietyActiveFlag       CHAR(1)      = 'A';     -- Niv_Society_Registrations.isactive
    DECLARE @VendorContractPending   CHAR(1)      = 'P';     -- Niv_Vendor.contract_status = pending
    DECLARE @GuardUserType           CHAR(1)      = 'G';     -- KYC user_type / staff_type = guard
    DECLARE @KycDocumentInactiveFlag CHAR(1)      = 'N';     -- NIV_Vendor_KYC_Documents.is_active = no
    DECLARE @KycPendingStatus        CHAR(1)      = 'P';     -- KYC status: pending
    DECLARE @KycRejectedStatus       CHAR(1)      = 'R';     -- KYC status: rejected
    DECLARE @StaffPendingStatus      CHAR(1)      = 'P';     -- Niv_Staff_Details.status: pending
    DECLARE @StaffInactiveStatus     CHAR(1)      = 'N';     -- Niv_Staff_Details.status: not active
    ---------------------------------------------------------------------------
    -- 2. Response variables (the envelope is built once, at the very end)
    ---------------------------------------------------------------------------
    DECLARE @StatusCode INT              = NULL;    -- NULL = no outcome yet, processing continues
    DECLARE @ErrorCode  VARCHAR(50)      = NULL;    -- Machine readable code (client logic)
    DECLARE @ErrorField VARCHAR(50)      = NULL;    -- Offending parameter, when applicable
    DECLARE @Message    NVARCHAR(500)    = NULL;    -- Human readable message
    DECLARE @DataJson   NVARCHAR(MAX)    = NULL;    -- Payload for successful / informational outcomes
    DECLARE @ErrorJson  NVARCHAR(MAX)    = NULL;    -- Error object built from @ErrorCode / @ErrorField
    DECLARE @Response   NVARCHAR(MAX)    = NULL;    -- Final JSON document
    DECLARE @RequestId  UNIQUEIDENTIFIER = NEWID(); -- Correlation id returned to the client and stored as trace_id in Niv_Error_Log
    ---------------------------------------------------------------------------
    -- 3. Working variables
    ---------------------------------------------------------------------------
    DECLARE @Now                   DATETIME = GETDATE();   -- See note S3
    DECLARE @ExpiresOn             DATETIME;
    DECLARE @VendorId              BIGINT;
    DECLARE @SocId                 BIGINT;
    DECLARE @MpinId                BIGINT;
    DECLARE @OtpId                 BIGINT;
    DECLARE @OtpAttempts           INT;
    DECLARE @OtpIsUsed             BIT;
    DECLARE @OtpExpiresAt          DATETIME;
    DECLARE @NewOtp                VARCHAR(20);
    DECLARE @IsOtpValid            BIT      = 0;
    DECLARE @PlainRefreshToken     VARCHAR(500);           -- Returned in data.refreshToken on HTTP 200 only
    DECLARE @EncryptedRefreshToken VARBINARY(MAX);
    -- IP validation helpers
    DECLARE @IsValidIP             BIT      = 0;
    DECLARE @ColonCount            INT      = 0;
    DECLARE @DblColonCount         INT;
    DECLARE @V6Left                VARCHAR(500);
    DECLARE @V6Right               VARCHAR(500);
    DECLARE @V6Pos                 INT;
    -- Details captured by the CATCH block (written to dbo.Niv_Error_Log, never sent to the client)
    DECLARE @ErrNumber             INT;
    DECLARE @ErrLine               INT;
    DECLARE @ErrMessage            NVARCHAR(4000);
    DECLARE @ProcedureName         NVARCHAR(200);
    BEGIN TRY
        -----------------------------------------------------------------------
        -- 4. Normalise inputs
        -----------------------------------------------------------------------
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd,         '')));
        SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo,         '')));
        SET @otp           = LTRIM(RTRIM(ISNULL(@otp,           '')));
        -----------------------------------------------------------------------
        -- 5. Mandatory parameter validation (HTTP 400)
        -----------------------------------------------------------------------
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'MISSING_SESSION_TOKEN';
            SET @ErrorField = 'session_token';
            SET @Message    = N'Session token is required.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'MISSING_IP_ADDRESS';
            SET @ErrorField = 'ipadd';
            SET @Message    = N'Process declined. IP address is required.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'MISSING_DEVICE_INFO';
            SET @ErrorField = 'dinfo';
            SET @Message    = N'Process declined. Device information is required.';
        END
        ELSE IF @otp = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'MISSING_OTP';
            SET @ErrorField = 'otp';
            SET @Message    = N'OTP is required.';
        END
        -----------------------------------------------------------------------
        -- 6. IP address validation (HTTP 400)
        -----------------------------------------------------------------------
        IF @StatusCode IS NULL
        BEGIN
            SET @ColonCount = LEN(@ipadd) - LEN(REPLACE(@ipadd, ':', ''));
            -- The longest valid textual IPv6 address is 45 characters; anything longer is invalid.
            IF LEN(@ipadd) <= 45
            BEGIN
                IF @ipadd LIKE '%.%' AND @ColonCount = 0
                BEGIN
                    -----------------------------------------------------------
                    -- Candidate IPv4: dotted quad, exactly 4 octets, each octet
                    -- 0-255 with no leading zeros.
                    -----------------------------------------------------------
                    IF  @ipadd LIKE '[0-9]%.[0-9]%.[0-9]%.[0-9]%'
                    AND (LEN(@ipadd) - LEN(REPLACE(@ipadd, '.', ''))) = 3
                    AND @ipadd NOT LIKE '%[^0-9.]%'
                    AND @ipadd NOT LIKE '%..%'
                    AND @ipadd NOT LIKE '.%'
                    AND @ipadd NOT LIKE '%.'
                    AND NOT EXISTS (SELECT 1
                                    FROM   STRING_SPLIT(@ipadd, '.') AS s
                                    WHERE  LEN(s.value) = 0
                                       OR  LEN(s.value) > 3
                                       OR  TRY_CAST(s.value AS INT) IS NULL
                                       OR  TRY_CAST(s.value AS INT) > 255
                                       OR (LEN(s.value) > 1 AND LEFT(s.value, 1) = '0'))
                    BEGIN
                        SET @IsValidIP = 1;
                    END
                END
                ELSE IF @ColonCount >= 2 AND @ipadd NOT LIKE '%.%'
                BEGIN
                    -----------------------------------------------------------
                    -- Candidate IPv6: only hex digits and colons, at most one
                    -- "::" compression, every group 1-4 hex characters, exactly
                    -- 8 groups when uncompressed or <= 7 explicit groups when
                    -- compressed. (IPv4-mapped forms such as ::ffff:1.2.3.4
                    -- are intentionally not accepted.)
                    -----------------------------------------------------------
                    IF  @ipadd NOT LIKE '%[^0-9A-Fa-f:]%'
                    AND @ipadd NOT LIKE '%:::%'
                    BEGIN
                        SET @DblColonCount = (LEN(@ipadd) - LEN(REPLACE(@ipadd, '::', ''))) / 2;
                        IF @DblColonCount = 1
                        BEGIN
                            -- Compressed form: split around "::" and validate both halves.
                            SET @V6Pos   = CHARINDEX('::', @ipadd);
                            SET @V6Left  = LEFT(@ipadd, @V6Pos - 1);
                            SET @V6Right = SUBSTRING(@ipadd, @V6Pos + 2, LEN(@ipadd));
                            -- Neither half may start or end with a single colon.
                            IF  @V6Left  NOT LIKE ':%' AND @V6Left  NOT LIKE '%:'
                            AND @V6Right NOT LIKE ':%' AND @V6Right NOT LIKE '%:'
                            AND (  ISNULL((SELECT COUNT(*) FROM STRING_SPLIT(@V6Left,  ':') AS s WHERE s.value <> ''), 0)
                                 + ISNULL((SELECT COUNT(*) FROM STRING_SPLIT(@V6Right, ':') AS s WHERE s.value <> ''), 0)
                                ) <= 7
                            AND NOT EXISTS (SELECT 1
                                            FROM   STRING_SPLIT(@V6Left, ':') AS s
                                            WHERE  s.value <> ''
                                              AND (LEN(s.value) > 4 OR s.value LIKE '%[^0-9A-Fa-f]%'))
                            AND NOT EXISTS (SELECT 1
                                            FROM   STRING_SPLIT(@V6Right, ':') AS s
                                            WHERE  s.value <> ''
                                              AND (LEN(s.value) > 4 OR s.value LIKE '%[^0-9A-Fa-f]%'))
                            BEGIN
                                SET @IsValidIP = 1;
                            END
                        END
                        ELSE IF @DblColonCount = 0
                        BEGIN
                            -- Full form: exactly 8 groups of 1-4 hex characters.
                            IF  @ipadd NOT LIKE ':%'
                            AND @ipadd NOT LIKE '%:'
                            AND (SELECT COUNT(*) FROM STRING_SPLIT(@ipadd, ':')) = 8
                            AND NOT EXISTS (SELECT 1
                                            FROM   STRING_SPLIT(@ipadd, ':') AS s
                                            WHERE  LEN(s.value) = 0
                                               OR  LEN(s.value) > 4
                                               OR  s.value LIKE '%[^0-9A-Fa-f]%')
                            BEGIN
                                SET @IsValidIP = 1;
                            END
                        END
                        -- @DblColonCount > 1 stays invalid: more than one "::" is not legal IPv6.
                    END
                END
            END
            IF @IsValidIP = 0
            BEGIN
                SET @StatusCode = 400;
                SET @ErrorCode  = 'INVALID_IP_ADDRESS';
                SET @ErrorField = 'ipadd';
                SET @Message    = N'Request declined. Invalid IP address.';
            END
        END
        -----------------------------------------------------------------------
        -- 7. Business processing (single transaction)
        -----------------------------------------------------------------------
        IF @StatusCode IS NULL
        BEGIN
            BEGIN TRANSACTION;
            -------------------------------------------------------------------
            -- 7.1 Resolve vendor and society from the active web session (HTTP 401)
            --     The token is stored encrypted, so it is decrypted for comparison
            --     (see note S4). Expired sessions are rejected.
            -------------------------------------------------------------------
            SELECT TOP (1)
                   @VendorId = s.Vendorid,
                   @SocId    = s.soc_id
            FROM   dbo.NIV_Vendor_Sessions AS s
            WHERE  s.isactive     = @SessionActiveFlag
              AND  s.login_method = @LoginMethodWeb
              AND  (s.expires_on IS NULL OR s.expires_on > @Now)
              AND  (
                        CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, s.refresh_token)) = @session_token
                     OR CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, s.session_token)) = @session_token
                   )
            ORDER BY s.lastactivity_On DESC;                 -- Most recently used session wins
            IF @VendorId IS NULL
            BEGIN
                SET @StatusCode = 401;
                SET @ErrorCode  = 'SESSION_INVALID';
                SET @Message    = N'Session is invalid or has expired. Please login again.';
            END
            -------------------------------------------------------------------
            -- 7.2 Society must be active (HTTP 403)
            -------------------------------------------------------------------
            IF @StatusCode IS NULL
            BEGIN
                IF NOT EXISTS (SELECT 1
                               FROM   dbo.Niv_Society_Registrations
                               WHERE  soc_id   = @SocId
                                 AND  isactive = @SocietyActiveFlag)
                BEGIN
                    SET @StatusCode = 403;
                    SET @ErrorCode  = 'SOCIETY_INACTIVE';
                    SET @Message    = N'Society not found or not active.';
                END
            END
            -------------------------------------------------------------------
            -- 7.3 Vendor eligibility (HTTP 403)
            --     Guarded so it can never overwrite an earlier outcome.
            --     The checks run in a fixed order; the first failure wins.
            -------------------------------------------------------------------
            IF @StatusCode IS NULL
            BEGIN
                IF EXISTS (SELECT 1
                           FROM   dbo.Niv_Vendor
                           WHERE  vendor_id       = @VendorId
                             AND  society_id      = @SocId
                             AND  contract_status = @VendorContractPending)
                BEGIN
                    -- Vendor contract is still pending.
                    SET @StatusCode = 403;
                    SET @ErrorCode  = 'VENDOR_NOT_ACTIVE';
                    SET @Message    = N'Vendor is not in active state.';
                END
                ELSE IF EXISTS (SELECT 1
                                FROM   dbo.NIV_Vendor_KYC_Documents
                                WHERE  vendorid  = @VendorId
                                  AND  user_type = @GuardUserType
                                  AND  soc_id    = @SocId
                                  AND  status    IN (@KycPendingStatus, @KycRejectedStatus)
                                  AND  is_active = @KycDocumentInactiveFlag)
                BEGIN
                    -- KYC documents are pending or rejected and not active.
                    SET @StatusCode = 403;
                    SET @ErrorCode  = 'VENDOR_KYC_INCOMPLETE';
                    SET @Message    = N'Vendor KYC is not completed.';
                END
                ELSE IF EXISTS (SELECT 1
                                FROM   dbo.Niv_Staff_Details
                                WHERE  vendor_id  = @VendorId
                                  AND  staff_type = @GuardUserType
                                  AND  soc_id     = @SocId
                                  AND  status     IN (@StaffPendingStatus, @StaffInactiveStatus))
                BEGIN
                    -- Staff record is pending or not active.
                    SET @StatusCode = 403;
                    SET @ErrorCode  = 'STAFF_NOT_ACTIVE';
                    SET @Message    = N'Staff account is not in active state.';
                END
            END
            -------------------------------------------------------------------
            -- 7.4 Load the MPIN and the latest OTP record
            -------------------------------------------------------------------
            IF @StatusCode IS NULL
            BEGIN
                SELECT TOP (1)
                       @MpinId = m.vendor_mpin_id
                FROM   dbo.NIV_Vendor_MPIN_Details AS m
                WHERE  m.vendorid = @VendorId
                  AND  m.isactive = @MpinActiveFlag;
                SELECT TOP (1)
                       @OtpId        = o.otp_id,
                       @OtpAttempts  = ISNULL(o.attempts, 0),
                       @OtpIsUsed    = ISNULL(o.is_used, 0),
                       @OtpExpiresAt = o.expires_at
                FROM   dbo.NIV_Guard_Otp_Verifications AS o WITH (UPDLOCK, ROWLOCK)
                WHERE  o.vendor_id  = @VendorId
                  AND  o.otp_type   = @OtpType
                  AND  o.identifier = @OtpIdentifier
                ORDER BY o.otp_id DESC;                      -- Latest OTP wins
            END
            -------------------------------------------------------------------
            -- 7.5 Evaluate the OTP record
            -------------------------------------------------------------------
            IF @StatusCode IS NULL
            BEGIN
                IF @OtpId IS NULL
                BEGIN
                    -- No OTP was ever issued for this vendor (HTTP 404).
                    SET @StatusCode = 404;
                    SET @ErrorCode  = 'OTP_NOT_FOUND';
                    SET @Message    = N'OTP not found. Please request a new OTP.';
                END
                ELSE IF @OtpIsUsed = 1
                BEGIN
                    -- OTP already verified earlier (HTTP 409). The OTP value is NOT accepted
                    -- again; the client is only told what the next step is.
                    -- No refresh token is returned on this path.
                    SET @StatusCode = 409;
                    SET @ErrorCode  = 'OTP_ALREADY_VERIFIED';
                    SET @DataJson   = (SELECT CAST(1 AS BIT) AS otpVerified,
                                              CAST(CASE WHEN @MpinId IS NULL THEN 1 ELSE 0 END AS BIT) AS mpinRequired,
                                              CASE WHEN @MpinId IS not NULL THEN 'CREATE_MPIN' ELSE 'LOGIN' END AS nextStep
                                       FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
                    SET @Message    = CASE WHEN @MpinId IS not NULL
                                           THEN N'OTP has already been verified. Please create your MPIN to continue.'
                                           ELSE N'OTP has already been verified and MPIN is created. Please proceed to login.'
                                      END;
                END
                ELSE IF @OtpAttempts > @MaxOtpAttempts
                BEGIN
                    -- Too many attempts / resends (HTTP 429). No new OTP is issued here;
                    -- unlocking is decided by the OTP guard procedure.
                    SET @StatusCode = 429;
                    SET @ErrorCode  = 'OTP_ATTEMPTS_EXCEEDED';
                    SET @Message    = N'OTP attempt limit exceeded. Please try again later.';
                END
                ELSE IF ISNULL(@OtpExpiresAt, '19000101') <= @Now
                BEGIN
                    -- OTP expired: ask the guard for a fresh OTP (HTTP 410, or 429 if refused).
                    -- The new OTP is delivered by the guard and is never returned to the client.
                    EXEC dbo.usp_generate_otp_guard
                         @vendor_id   = @VendorId,
                         @identifier  = @OtpIdentifier,
                         @otp_type    = @OtpType,
                         @ttl_seconds = @OtpTtlSeconds,
                         @otp         = @NewOtp OUTPUT;
                    IF @NewOtp IS NULL
                    BEGIN
                        SET @StatusCode = 429;
                        SET @ErrorCode  = 'OTP_RATE_LIMITED';
                        SET @Message    = N'Unable to generate OTP at this time. Please try again later.';
                    END
                    ELSE
                    BEGIN
                        SET @StatusCode = 410;
                        SET @ErrorCode  = 'OTP_EXPIRED';
                        SET @DataJson   = (SELECT CAST(1 AS BIT) AS otpResent
                                           FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
                        SET @Message    = N'OTP has expired. A new OTP has been sent successfully.';
                    END
                END
                ELSE
                BEGIN
                    -----------------------------------------------------------
                    -- OTP is present, unused, within the attempt limit and not
                    -- expired: let the guard verify the value.
                    -----------------------------------------------------------
                    EXEC dbo.usp_verify_otp_guard
                         @vendor_id  = @VendorId,
                         @identifier = @OtpIdentifier,
                         @otp_type   = @OtpType,
                         @otp        = @otp,
                         @is_valid   = @IsOtpValid OUTPUT;
                    IF ISNULL(@IsOtpValid, 0) <> 1
                    BEGIN
                        -- Wrong OTP (HTTP 422). The transaction is still committed below
                        -- so the attempt counter recorded by the guard is kept.
                        SET @StatusCode = 422;
                        SET @ErrorCode  = 'INVALID_OTP';
                        SET @ErrorField = 'otp';
                        SET @Message    = N'Invalid OTP. Please check and try again.';
                    END
                    ELSE
                    BEGIN
                        -------------------------------------------------------
                        -- Correct OTP: rotate the refresh token and refresh the
                        -- session details (HTTP 200).
                        -- @PlainRefreshToken is returned in data.refreshToken
                        -- and cleared once the response has been built.
                        -------------------------------------------------------
                        SET @PlainRefreshToken     = CONCAT(@VendorId, '_refresh_', CONVERT(VARCHAR(64), CRYPT_GEN_RANDOM(32), 2));
                        SET @EncryptedRefreshToken = ENCRYPTBYPASSPHRASE(@PassPhrase, @PlainRefreshToken);
                        SET @ExpiresOn             = DATEADD(DAY, @SessionDays, @Now);
                        -- Only the session that was presented is refreshed. It is matched
                        -- on either token column, exactly as in 7.1.
                        UPDATE dbo.NIV_Vendor_Sessions WITH (ROWLOCK)
                        SET    refresh_token   = @EncryptedRefreshToken,
                               device_info     = @dinfo,
                               ipaddress       = @ipadd,
                               lastactivity_On = @Now,
                               expires_on      = @ExpiresOn
                        WHERE  Vendorid      = @VendorId
                          AND  soc_id        = @SocId
                          AND  login_method  = @LoginMethodWeb
                          AND  isactive      = @SessionActiveFlag
                          AND  (
                                    CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, refresh_token)) = @session_token
                                 OR CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, session_token)) = @session_token
                               );
                        -- The session was found a moment ago; if nothing was updated something
                        -- is wrong, so raise an error and let the CATCH block roll back and log it.
                        IF @@ROWCOUNT = 0
                        BEGIN
                            THROW 50001, 'Session refresh affected no rows.', 1;
                        END
                        SET @StatusCode = 200;
                        SET @ErrorCode  = NULL;
                        SET @DataJson   = (SELECT CAST(1 AS BIT) AS otpVerified,
                                                  CAST(CASE WHEN @MpinId IS NULL THEN 1 ELSE 0 END AS BIT) AS mpinRequired,
                                                  CASE WHEN @MpinId IS NULL THEN 'CREATE_MPIN' ELSE 'LOGIN' END AS nextStep,
                                                  @PlainRefreshToken AS refreshToken
                                           FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
                        SET @Message    = CASE WHEN @MpinId IS NULL
                                               THEN N'OTP verified successfully. Please create your MPIN to continue.'
                                               ELSE N'OTP verified successfully. Please proceed to login.'
                                          END;
                    END
                END
            END
            -------------------------------------------------------------------
            -- 7.6 Commit. Business outcomes (401, 403, 404, 409, 410, 422, 429, 200)
            --     are all committed on purpose so that OTP attempt counters and
            --     regenerated OTPs written by the guard procedures are kept.
            -------------------------------------------------------------------
            IF @@TRANCOUNT > 0
            BEGIN
                COMMIT TRANSACTION;
            END
        END
    END TRY
    BEGIN CATCH
        -----------------------------------------------------------------------
        -- 8. Unexpected error: roll back, log, and return HTTP 500
        -----------------------------------------------------------------------
        IF @@TRANCOUNT > 0
        BEGIN
            ROLLBACK TRANSACTION;
        END
        SET @ErrNumber     = ERROR_NUMBER();
        SET @ErrLine       = ERROR_LINE();
        SET @ErrMessage    = ERROR_MESSAGE();
        SET @ProcedureName = ISNULL(ERROR_PROCEDURE(), OBJECT_NAME(@@PROCID));
        -- Logging must never mask the original error, so it has its own TRY...CATCH.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@RequestId, @ProcedureName, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Nothing more can be done if the log insert itself fails.
        END CATCH
        -- Internal details are never returned to the client; support can find the
        -- row in Niv_Error_Log using the requestId.
        SET @StatusCode          = 500;
        SET @ErrorCode           = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField          = NULL;
        SET @Message             = N'An unexpected error occurred. Please try again later.';
        SET @DataJson            = NULL;          -- Rolled back, so any generated token is void
        SET @PlainRefreshToken   = NULL;
    END CATCH
    ---------------------------------------------------------------------------
    -- 9. Build the response once
    ---------------------------------------------------------------------------
    IF @ErrorCode IS NOT NULL
    BEGIN
        SET @ErrorJson = (SELECT @ErrorCode  AS code,
                                 @ErrorField AS field
                          FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES);
    END
    SET @Response = (SELECT CAST(CASE WHEN @StatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS success,
                            @StatusCode                                                             AS statusCode,
                            @Message                                                                AS message,
                            JSON_QUERY(@DataJson)                                                   AS [data],
                            JSON_QUERY(@ErrorJson)                                                  AS [error],
                            CONVERT(VARCHAR(36), @RequestId)                                        AS requestId,
                            CONVERT(VARCHAR(33), SYSUTCDATETIME(), 126) + 'Z'                       AS [timestamp]
                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES);
    -- The plain token only needs to live until the response is built.
    SET @PlainRefreshToken = NULL;
    SELECT @Response AS Response;
    -- -------------------------------------------------------------------------
    -- Notes
    --   S1  The pass phrase is hard-coded. Move it to a certificate / symmetric key
    --       or an external secret store.
    --   S2  @OtpTtlSeconds = 3000 is 50 minutes; typical OTP validity is 60-300 seconds.
    --   S3  GETDATE() is server local time. Prefer SYSUTCDATETIME() if the columns
    --       are (or can be migrated to) UTC.
    --   S4  Decrypting every session row on each call cannot use an index. Consider a
    --       hashed token column (SHA2_256) that can be indexed and compared directly.
    -- -------------------------------------------------------------------------
END
GO
