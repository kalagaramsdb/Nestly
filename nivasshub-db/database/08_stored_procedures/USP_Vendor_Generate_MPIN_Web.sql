/****** Object:  StoredProcedure [dbo].[USP_Vendor_Generate_MPIN_Web]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-11-06 - Venkata Ramana   (was mistyped as "2026-11-2026"; correct if different)
-- Modified:    2026-11-06 - Venkata Ramana: TRY/CATCH, transaction handling, error logging,
--                           standard JSON response, HTTP status codes, bug fixes
-- Modified:    2026-11-24 - Venkata Ramana: FCM device token registration, validation fixes,
--                           FCM upsert moved inside the transaction
-- Modified:    2026-12-03 - Venkata Ramana: FCM upsert keyed on fcm_token (same as
--                           USP_Vendor_Login_Web Revision 7), device platform validation
-- Description: Web login step for a guard (vendor staff) after OTP verification.
--              1. Validates the input parameters (session token, IP, device, MPIN,
--                 device platform, FCM token).
--              2. Locates the caller's PENDING web session (OTP verified, login incomplete).
--              3. Checks that the society, vendor contract, KYC and staff record are active.
--              4. Loads the MPIN record and confirms the latest guard-login OTP is verified.
--              5. First time  (MPIN status 'P'): stores the MPIN encrypted and activates it.
--                 Next times  (MPIN status 'A'): the supplied MPIN must match the stored MPIN.
--              6. Issues a new refresh token and activates the session for @SessionDays days.
--              7. Registers / refreshes the device FCM token. The FCM token is the UNIQUE KEY of
--                 NIV_FCM_Device_Token_Vendor (unique index on fcm_token): if the token already
--                 exists - owned by this vendor or by another vendor who used the same browser /
--                 device before - the row is re-assigned to the vendor who is logging in now;
--                 otherwise a new row is inserted.
--              All database changes happen in ONE transaction: all succeed or none are saved.
--
-- Parameters:
--   @session_token    Session token or refresh token handed out after OTP verification.
--   @ipadd            Client IPv4 / IPv6 address (validated, max 45 characters).
--   @dinfo            Client device information.
--   @mpin             Exactly 4 digits.
--   @fcm_token        Firebase Cloud Messaging device token used for push notifications.
--   @device_platform  'WEB' | 'IOS' | 'ANDROID' (case-insensitive, stored upper case).
--
-- Returns:     One row, one column [response], holding a JSON document:
--   {
--     "success"     : true | false,
--     "status_code" : 200 | 400 | 401 | 403 | 404 | 409 | 422 | 500,
--     "message"     : "Human readable message",
--     "data"        : { "refresh_token": "...", "expires_on": "...", "mpin_generated": true|false } | null,
--     "error"       : { "code": "MACHINE_READABLE_CODE", "field": "param name or null" } | null,
--     "meta"        : { "request_id": "GUID (= trace_id in Niv_Error_Log)", "timestamp": "UTC ISO-8601" }
--   }
--
-- HTTP status code map:
--   200 OK                     Login successful (MPIN generated or verified)
--   400 Bad Request            A required parameter is missing
--   401 Unauthorized           Session invalid / expired, or the MPIN is wrong
--   403 Forbidden              Society inactive, vendor / KYC / staff not active, OTP not verified
--   404 Not Found              MPIN record does not exist for the vendor
--   409 Conflict               Session or MPIN changed by a parallel request (client may retry)
--   422 Unprocessable Entity   Parameter present but format is invalid (MPIN, IP address,
--                              INVALID_DEVICE_PLATFORM)
--   500 Internal Server Error  Unexpected failure; details are written to Niv_Error_Log
--
-- Recommendations (referenced in the code):
--   R1  The pass phrase is hard coded. Move it to a secured store (key vault / certificate
--       or symmetric key) and rotate it. Anyone who can read this procedure can read it.
--   R2  The session lookup decrypts every pending web session (non-sargable). Store a
--       SHA-256 hash of the token in an indexed column and compare on the hash instead.
--   R3  Add a failed-MPIN attempt counter with temporary lock-out to stop brute forcing
--       of the 4 digit MPIN, and give the OTP an expiry / "used once" rule.
--   R4  GETDATE() is server local time. Prefer SYSUTCDATETIME() and datetime2 columns.
--       Kept as GETDATE() here so it stays consistent with the data already stored.
--   R5  RESOLVED 2026-12-03: the FCM upsert is keyed on fcm_token (unique index), same as
--       USP_Vendor_Login_Web Revision 7. The token follows the last login on that device.
--       Required: exactly ONE unique index on fcm_token alone (EXEC sp_helpindex on
--       NIV_FCM_Device_Token_Vendor). A unique index on (vendorid, device_platform) would
--       bring the HTTP 500 back.
--   R6  RESOLVED 2026-12-03: @device_platform is upper-cased and validated against
--       WEB / IOS / ANDROID (422 INVALID_DEVICE_PLATFORM).
--
-- Change log:
--   Date        By              Description
--   ----------  --------------  ----------------------------------------------------------
--   2026-12-03  Venkata Ramana  * FCM upsert now follows USP_Vendor_Login_Web Revision 7: keyed on
--                                 fcm_token (the unique index), not vendorid + device_platform.
--                                 BUG: a second vendor logging in with a token already stored for
--                                 another vendor ran the INSERT, hit the unique index (2601/2627)
--                                 and received HTTP 500, rolling back the session and MPIN too.
--                               * Existing token row is re-assigned to the logging-in vendor and
--                                 reactivated; INSERT only for a brand-new token. Other tokens of
--                                 the same vendor are not deactivated.
--                               * Existence re-checked with NOT EXISTS instead of @@ROWCOUNT.
--                               * updated_on on INSERT is @Now (was 1900-01-01).
--                               * @device_platform upper-cased and validated (WEB/IOS/ANDROID, 422).
--   2026-11-24  Venkata Ramana  * Added parameters @fcm_token and @device_platform; FCM token
--                                 is now registered (insert) or refreshed (update) in
--                                 NIV_FCM_Device_Token_Vendor on a successful login.
--                               * BUG: the FCM insert/update ran AFTER COMMIT. If it failed,
--                                 the CATCH returned 500 although the session was already
--                                 activated and the MPIN stored, and the client never got its
--                                 refresh token. Moved inside the transaction, before COMMIT.
--                               * BUG: FCM "IF NOT EXISTS ... INSERT ELSE UPDATE" was not
--                                 concurrency safe (two parallel logins could insert two
--                                 active rows). Replaced by UPDATE (UPDLOCK, HOLDLOCK)
--                                 followed by INSERT when no row was updated.
--                               * BUG: FCM update never set updated_on (stayed 1900-01-01).
--                                 Now set to @Now. Insert uses @Now instead of a second
--                                 GETDATE() call so all timestamps in one request match.
--                               * BUG: missing @device_platform returned error code
--                                 'MISSING_MPIN' and field 'device_paltform' (typo). Now
--                                 'MISSING_DEVICE_PLATFORM' / 'device_platform'.
--                               * BUG: missing @fcm_token returned error code 'fcm_token',
--                                 field 'mpin' and message "Process Declained". Now
--                                 'MISSING_FCM_TOKEN' / 'fcm_token' / "FCM token is required."
--                               * BUG: @StoredMpin was VARCHAR(4); a longer stored value was
--                                 silently truncated before the comparison. Widened to
--                                 VARCHAR(100) so the comparison is exact.
--                               * Header: documented the new parameters, fixed the Create
--                                 date typo, added R5 and R6.
--                               * ALTER changed to CREATE OR ALTER (as already stated in the
--                                 2026-11-06 entry); FCM T-SQL keywords normalized to upper
--                                 case, indentation aligned with the rest of the procedure.
--   2026-11-06  Venkata Ramana  * Added SET XACT_ABORT ON, TRY/CATCH, BEGIN/COMMIT/ROLLBACK
--                                 with XACT_STATE() check.
--                               * CATCH block now writes to dbo.Niv_Error_Log (trace_id =
--                                 @RequestId) and returns a generic 500 (no internal text).
--                               * Removed the leftover template line
--                                 "SELECT <@Param1, sysname, @p1> ..." which is invalid T-SQL.
--                               * Procedure now returns the JSON response (it returned nothing).
--                               * Response replaced by standard envelope:
--                                 success / status_code / message / data / error / meta.
--                               * Status codes replaced by plain HTTP codes: 423 -> 403,
--                                 428 -> 403, wrong MPIN 403 -> 401.
--                               * BUG: @mpin was VARCHAR(4); "12345" was silently truncated to
--                                 "1234" and accepted. Parameter widened to VARCHAR(100).
--                               * BUG: token comparison was case-insensitive (database
--                                 collation). Now compared with a binary collation.
--                               * BUG: UPDATE of the session lacked the login_method = 'W'
--                                 filter used by the lookup. Added.
--                               * BUG: login_method was not table-qualified. Qualified.
--                               * Removed needless UPDLOCK on the (read-only) OTP row.
--                               * Success message differs for first-time MPIN generation.
--                               * Corrected misspelt words, normalized naming, indentation
--                                 and keyword casing; CREATE changed to CREATE OR ALTER.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Vendor_Generate_MPIN_Web]
    @session_token   VARCHAR(MAX),
    @ipadd           VARCHAR(100),
    @dinfo           VARCHAR(100),
    @mpin            VARCHAR(100),          -- widened from VARCHAR(4): stops silent truncation
    @fcm_token       VARCHAR(900),
    @device_platform VARCHAR(200)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;                   -- any run-time error dooms the transaction (handled in CATCH)
    -------------------------------------------------------------------------
    -- Constants
    -------------------------------------------------------------------------
    DECLARE @PassPhrase               VARCHAR(100) = 'KTS';  -- See recommendation R1
    DECLARE @OtpType                  VARCHAR(50)  = 'GL';   -- OTP type: guard login
    DECLARE @OtpIdentifier            VARCHAR(500) = 'M';    -- OTP channel: mobile
    DECLARE @LoginMethodWeb           VARCHAR(10)  = 'W';    -- NIV_Vendor_Sessions.login_method : web
    DECLARE @SessionDays              INT          = 10;     -- Session validity in days
    DECLARE @SessionPendingFlag       CHAR(1)      = 'P';    -- NIV_Vendor_Sessions.isactive : pending (OTP verified, login not complete)
    DECLARE @SessionActiveFlag        CHAR(1)      = 'A';    -- NIV_Vendor_Sessions.isactive : active
    DECLARE @MpinPendingFlag          CHAR(1)      = 'P';    -- NIV_Vendor_MPIN_Details.isactive : MPIN not yet generated
    DECLARE @MpinActiveFlag           CHAR(1)      = 'A';    -- NIV_Vendor_MPIN_Details.isactive : MPIN generated
    DECLARE @SocietyActiveFlag        CHAR(1)      = 'A';    -- Niv_Society_Registrations.isactive : active
    DECLARE @FcmActiveFlag            CHAR(1)      = 'A';    -- NIV_FCM_Device_Token_Vendor.isactive : active
    -- Vendor eligibility constants. CONFIRM these values against your data.
    DECLARE @VendorContractPending    VARCHAR(10)  = 'P';    -- Niv_Vendor.contract_status : pending
    DECLARE @GuardUserType            VARCHAR(10)  = 'G';    -- user_type / staff_type : guard
    DECLARE @KycPendingStatus         VARCHAR(10)  = 'P';    -- NIV_Vendor_KYC_Documents.status : pending
    DECLARE @KycRejectedStatus        VARCHAR(10)  = 'R';    -- NIV_Vendor_KYC_Documents.status : rejected
    DECLARE @KycDocumentInactiveFlag  VARCHAR(10)  = 'N';    -- NIV_Vendor_KYC_Documents.is_active : not active
    DECLARE @StaffPendingStatus       VARCHAR(10)  = 'P';    -- Niv_Staff_Details.status : pending
    DECLARE @StaffInactiveStatus      VARCHAR(10)  = 'I';    -- Niv_Staff_Details.status : inactive
    -------------------------------------------------------------------------
    -- Response variables
    -------------------------------------------------------------------------
    DECLARE @StatusCode  INT              = NULL;            -- NULL = no outcome yet, processing continues
    DECLARE @ErrorCode   VARCHAR(50)      = NULL;            -- Machine readable code (client logic)
    DECLARE @ErrorField  VARCHAR(50)      = NULL;            -- Offending parameter, when applicable
    DECLARE @Message     NVARCHAR(500)    = NULL;            -- Human readable message
    DECLARE @DataJson    NVARCHAR(MAX)    = NULL;            -- Payload for the successful outcome
    DECLARE @ErrorJson   NVARCHAR(MAX)    = NULL;            -- Error object built from @ErrorCode / @ErrorField
    DECLARE @Response    NVARCHAR(MAX)    = NULL;            -- Final JSON document
    DECLARE @RequestId   UNIQUEIDENTIFIER = NEWID();         -- Correlation id (also stored as trace_id in Niv_Error_Log)
    DECLARE @Now         DATETIME         = GETDATE();       -- See recommendation R4
    -------------------------------------------------------------------------
    -- Error log variables (filled in the CATCH block only)
    -------------------------------------------------------------------------
    DECLARE @ErrNumber     INT;
    DECLARE @ErrMessage    NVARCHAR(4000);
    DECLARE @ErrLine       INT;
    DECLARE @ErrProcedure  NVARCHAR(200);
    -------------------------------------------------------------------------
    -- Working variables
    -------------------------------------------------------------------------
    DECLARE @ExpiresOn             DATETIME;
    DECLARE @VendorId              BIGINT;
    DECLARE @SocId                 BIGINT;
    DECLARE @MpinId                BIGINT;
    DECLARE @MpinStatus            CHAR(1);
    DECLARE @StoredMpin            VARCHAR(100);             -- widened from VARCHAR(4): exact comparison
    DECLARE @OtpId                 BIGINT;
    DECLARE @OtpIsUsed             BIT;
    DECLARE @PlainRefreshToken     VARCHAR(500);
    DECLARE @EncryptedRefreshToken VARBINARY(MAX);
    DECLARE @RowsAffected          INT;
    -- IP validation helpers
    DECLARE @IsValidIP      BIT = 0;
    DECLARE @ColonCount     INT = 0;
    DECLARE @DblColonCount  INT;
    DECLARE @V6Left         VARCHAR(500);
    DECLARE @V6Right        VARCHAR(500);
    DECLARE @V6Pos          INT;
    BEGIN TRY
        ---------------------------------------------------------------------
        -- 1. Normalize input (NULL -> empty string, trim blanks)
        ---------------------------------------------------------------------
        SET @session_token   = LTRIM(RTRIM(ISNULL(@session_token,   '')));
        SET @ipadd           = LTRIM(RTRIM(ISNULL(@ipadd,           '')));
        SET @dinfo           = LTRIM(RTRIM(ISNULL(@dinfo,           '')));
        SET @mpin            = LTRIM(RTRIM(ISNULL(@mpin,            '')));
        SET @fcm_token       = LTRIM(RTRIM(ISNULL(@fcm_token,       '')));
        SET @device_platform = UPPER(LTRIM(RTRIM(ISNULL(@device_platform, ''))));   -- upper case: stable value under any collation
        ---------------------------------------------------------------------
        -- 2. Required parameters (HTTP 400). First failure wins.
        ---------------------------------------------------------------------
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
            SET @Message    = N'IP address is required.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'MISSING_DEVICE_INFO';
            SET @ErrorField = 'dinfo';
            SET @Message    = N'Device information is required.';
        END
        ELSE IF @mpin = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'MISSING_MPIN';
            SET @ErrorField = 'mpin';
            SET @Message    = N'MPIN is required.';
        END
        ELSE IF @device_platform = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'MISSING_DEVICE_PLATFORM';
            SET @ErrorField = 'device_platform';
            SET @Message    = N'Device platform is required.';
        END
        ELSE IF @fcm_token = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'MISSING_FCM_TOKEN';
            SET @ErrorField = 'fcm_token';
            SET @Message    = N'FCM token is required.';
        END
        ---------------------------------------------------------------------
        -- 3. Format validation (HTTP 422)
        ---------------------------------------------------------------------
        -- 3.1 MPIN must be exactly 4 digits
        IF @StatusCode IS NULL
           AND @mpin NOT LIKE '[0-9][0-9][0-9][0-9]'
        BEGIN
            SET @StatusCode = 422;
            SET @ErrorCode  = 'INVALID_MPIN_FORMAT';
            SET @ErrorField = 'mpin';
            SET @Message    = N'MPIN must be exactly 4 digits.';
        END
        -- 3.2 IP address must be a valid IPv4 or IPv6 literal
        IF @StatusCode IS NULL
        BEGIN
            SET @ColonCount = LEN(@ipadd) - LEN(REPLACE(@ipadd, ':', ''));
            -- The longest valid textual IPv6 address is 45 characters;
            -- anything longer is invalid.
            IF LEN(@ipadd) <= 45
            BEGIN
                IF @ipadd LIKE '%.%' AND @ColonCount = 0
                BEGIN
                    -------------------------------------------------------
                    -- Candidate IPv4: dotted quad, exactly 4 octets, each
                    -- octet 0-255 with no leading zeros.
                    -------------------------------------------------------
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
                    -------------------------------------------------------
                    -- Candidate IPv6: only hex digits and colons, at most
                    -- one "::" compression, every group 1-4 hex characters,
                    -- exactly 8 groups when uncompressed or <= 7 explicit
                    -- groups when compressed.
                    -- (IPv4-mapped forms such as ::ffff:1.2.3.4 are not
                    --  accepted by design.)
                    -------------------------------------------------------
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
                SET @StatusCode = 422;
                SET @ErrorCode  = 'INVALID_IP_ADDRESS';
                SET @ErrorField = 'ipadd';
                SET @Message    = N'Invalid IP address.';
            END
        END
        -- 3.3 Device platform must be one of the supported values (recommendation R6, resolved)
        IF @StatusCode IS NULL
           AND @device_platform NOT IN ('WEB', 'IOS', 'ANDROID')
        BEGIN
            SET @StatusCode = 422;
            SET @ErrorCode  = 'INVALID_DEVICE_PLATFORM';
            SET @ErrorField = 'device_platform';
            SET @Message    = N'Invalid device platform.';
        END
        ---------------------------------------------------------------------
        -- 4. Business processing (single transaction)
        ---------------------------------------------------------------------
        IF @StatusCode IS NULL
        BEGIN
            BEGIN TRANSACTION;
            -----------------------------------------------------------------
            -- 4.1 Locate the pending, non-expired web session (HTTP 401)
            --     Locked so a parallel call cannot activate the same session.
            --     Binary collation: the token comparison is case-SENSITIVE.
            --     See recommendation R2 (decrypting every row is slow).
            -----------------------------------------------------------------
            SELECT TOP (1)
                   @VendorId = s.Vendorid,
                   @SocId    = s.soc_id
            FROM   dbo.NIV_Vendor_Sessions AS s WITH (UPDLOCK, ROWLOCK)
            WHERE  s.isactive     = @SessionPendingFlag
              AND  s.login_method = @LoginMethodWeb
              AND  (s.expires_on IS NULL OR s.expires_on > @Now)
              AND  (
                       CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, s.refresh_token)) COLLATE Latin1_General_BIN2
                           = @session_token COLLATE Latin1_General_BIN2
                       OR
                       CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, s.session_token)) COLLATE Latin1_General_BIN2
                           = @session_token COLLATE Latin1_General_BIN2
                   );
            IF @VendorId IS NULL
            BEGIN
                SET @StatusCode = 401;
                SET @ErrorCode  = 'SESSION_INVALID';
                SET @Message    = N'Session is invalid or has expired. Please login again.';
            END
            -----------------------------------------------------------------
            -- 4.2 Society must be active (HTTP 403)
            -----------------------------------------------------------------
            IF @StatusCode IS NULL
               AND NOT EXISTS (SELECT 1
                               FROM   dbo.Niv_Society_Registrations
                               WHERE  soc_id   = @SocId
                                 AND  isactive = @SocietyActiveFlag)
            BEGIN
                SET @StatusCode = 403;
                SET @ErrorCode  = 'SOCIETY_INACTIVE';
                SET @Message    = N'Society not found or not active.';
            END
            -----------------------------------------------------------------
            -- 4.3 Vendor eligibility (HTTP 403)
            --     Guarded so it can never overwrite an earlier outcome.
            --     The checks run in a fixed order; the first failure wins.
            -----------------------------------------------------------------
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
                    SET @Message    = N'Vendor is not in active state.';
                END
            END
            -----------------------------------------------------------------
            -- 4.4 Load MPIN record (pending or active) and the latest OTP
            -----------------------------------------------------------------
            IF @StatusCode IS NULL
            BEGIN
                -- Latest MPIN record wins. Locked: it may be updated in 4.6.
                SELECT TOP (1)
                       @MpinId     = m.vendor_mpin_id,
                       @MpinStatus = m.isactive,
                       @StoredMpin = CONVERT(VARCHAR(100), DECRYPTBYPASSPHRASE(@PassPhrase, m.mpin))
                FROM   dbo.NIV_Vendor_MPIN_Details AS m WITH (UPDLOCK, ROWLOCK)
                WHERE  m.vendorid = @VendorId
                  AND  m.isactive IN (@MpinPendingFlag, @MpinActiveFlag)
                ORDER BY m.vendor_mpin_id DESC;
                -- Latest OTP wins. Read only, so no update lock is needed. See recommendation R3.
                SELECT TOP (1)
                       @OtpId     = o.otp_id,
                       @OtpIsUsed = ISNULL(o.is_used, 0)
                FROM   dbo.NIV_Guard_Otp_Verifications AS o
                WHERE  o.vendor_id  = @VendorId
                  AND  o.otp_type   = @OtpType
                  AND  o.identifier = @OtpIdentifier
                ORDER BY o.otp_id DESC;
                IF @MpinId IS NULL
                BEGIN
                    SET @StatusCode = 404;
                    SET @ErrorCode  = 'MPIN_NOT_FOUND';
                    SET @Message    = N'MPIN details not found. Please contact support.';
                END
                ELSE IF @OtpId IS NULL OR @OtpIsUsed = 0
                BEGIN
                    SET @StatusCode = 403;
                    SET @ErrorCode  = 'OTP_NOT_VERIFIED';
                    SET @Message    = N'OTP verification is required before setting or using the MPIN.';
                END
            END
            -----------------------------------------------------------------
            -- 4.5 Existing (active) MPIN: supplied MPIN must match (HTTP 401)
            -----------------------------------------------------------------
            IF @StatusCode IS NULL
               AND @MpinStatus = @MpinActiveFlag
               AND ISNULL(@StoredMpin, '') <> @mpin
            BEGIN
                SET @StatusCode = 401;
                SET @ErrorCode  = 'INVALID_MPIN';
                SET @ErrorField = 'mpin';
                SET @Message    = N'Invalid MPIN.';
            END
            -----------------------------------------------------------------
            -- 4.6 Success path: issue refresh token, activate session,
            --     (first time only) store the MPIN, register the FCM token
            -----------------------------------------------------------------
            IF @StatusCode IS NULL
            BEGIN
                SET @PlainRefreshToken     = CONCAT(@VendorId, '_refresh_', CONVERT(VARCHAR(64), CRYPT_GEN_RANDOM(32), 2));
                SET @EncryptedRefreshToken = ENCRYPTBYPASSPHRASE(@PassPhrase, @PlainRefreshToken);
                SET @ExpiresOn             = DATEADD(DAY, @SessionDays, @Now);
                -- Activate only the caller's own pending session
                -- (same predicate as the lookup in 4.1, including login_method).
                UPDATE dbo.NIV_Vendor_Sessions WITH (ROWLOCK)
                SET    refresh_token   = @EncryptedRefreshToken,
                       device_info     = @dinfo,
                       ipaddress       = @ipadd,
                       lastactivity_On = @Now,
                       expires_on      = @ExpiresOn,
                       isactive        = @SessionActiveFlag
                WHERE  Vendorid     = @VendorId
                  AND  soc_id       = @SocId
                  AND  isactive     = @SessionPendingFlag
                  AND  login_method = @LoginMethodWeb
                  AND  (
                           CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, refresh_token)) COLLATE Latin1_General_BIN2
                               = @session_token COLLATE Latin1_General_BIN2
                           OR
                           CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, session_token)) COLLATE Latin1_General_BIN2
                               = @session_token COLLATE Latin1_General_BIN2
                       );
                SET @RowsAffected = @@ROWCOUNT;
                IF @RowsAffected <> 1
                BEGIN
                    SET @StatusCode = 409;
                    SET @ErrorCode  = 'SESSION_CONFLICT';
                    SET @Message    = N'Session was modified by another request. Please try again.';
                END
                ELSE IF @MpinStatus = @MpinPendingFlag
                BEGIN
                    -- First time MPIN generation: store encrypted MPIN and activate it.
                    UPDATE dbo.NIV_Vendor_MPIN_Details WITH (ROWLOCK)
                    SET    mpin       = ENCRYPTBYPASSPHRASE(@PassPhrase, @mpin),
                           isactive   = @MpinActiveFlag,
                           updated_on = @Now,
                           updated_by = @VendorId
                    WHERE  vendor_mpin_id = @MpinId
                      AND  isactive       = @MpinPendingFlag;
                    SET @RowsAffected = @@ROWCOUNT;
                    IF @RowsAffected <> 1
                    BEGIN
                        SET @StatusCode = 409;
                        SET @ErrorCode  = 'MPIN_CONFLICT';
                        SET @Message    = N'MPIN was modified by another request. Please try again.';
                    END
                END
                -- FCM device token (inside the transaction: a failure here rolls back the
                -- session and MPIN changes too, so the client can simply retry).
                -- The FCM token identifies a device / browser install, NOT a user, and the table
                -- has a UNIQUE index on fcm_token. So the upsert is keyed on the TOKEN: if it already
                -- exists (this vendor, or another vendor who used the same device before) the row is
                -- re-assigned to the vendor logging in now; INSERT runs only for a brand-new token.
                -- Other tokens of this vendor (other devices) are left untouched.
                -- UPDLOCK + HOLDLOCK: two parallel logins with the same token cannot both INSERT.
                IF @StatusCode IS NULL
                BEGIN
                    UPDATE dbo.NIV_FCM_Device_Token_Vendor WITH (UPDLOCK, HOLDLOCK)
                    SET    vendorid        = @VendorId,
                           device_platform = @device_platform,
                           dinfo           = @dinfo,
                           ipadd           = @ipadd,
                           isactive        = @FcmActiveFlag,
                           updated_on      = @Now
                    WHERE  fcm_token = @fcm_token;
                    -- Re-check the table instead of trusting @@ROWCOUNT (a trigger can change it)
                    IF NOT EXISTS (SELECT 1
                                   FROM   dbo.NIV_FCM_Device_Token_Vendor WITH (UPDLOCK, HOLDLOCK)
                                   WHERE  fcm_token = @fcm_token)
                    BEGIN
                        INSERT INTO dbo.NIV_FCM_Device_Token_Vendor
                               (vendorid,  fcm_token,  device_platform,  dinfo,  ipadd,  isactive,       created_on, updated_on)
                        VALUES (@VendorId, @fcm_token, @device_platform, @dinfo, @ipadd, @FcmActiveFlag, @Now,       @Now);
                    END
                END
            END
            -----------------------------------------------------------------
            -- 4.7 Commit on success, roll back on any business failure
            -----------------------------------------------------------------
            IF @StatusCode IS NULL
            BEGIN
                COMMIT TRANSACTION;
                SET @StatusCode = 200;
                SET @Message    = CASE WHEN @MpinStatus = @MpinPendingFlag
                                       THEN N'MPIN generated and login successful.'
                                       ELSE N'Login successful.'
                                  END;
                SET @DataJson = (SELECT @PlainRefreshToken                    AS refresh_token,
                                        CONVERT(VARCHAR(19), @ExpiresOn, 126) AS expires_on,
                                        CAST(CASE WHEN @MpinStatus = @MpinPendingFlag
                                                  THEN 1 ELSE 0 END AS BIT)   AS mpin_generated
                                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
            END
            ELSE
            BEGIN
                ROLLBACK TRANSACTION;
            END
        END
    END TRY
    BEGIN CATCH
        -- Capture error details first: later statements would overwrite ERROR_*().
        SET @ErrNumber    = ERROR_NUMBER();
        SET @ErrMessage   = ERROR_MESSAGE();
        SET @ErrLine      = ERROR_LINE();
        SET @ErrProcedure = ISNULL(ERROR_PROCEDURE(), OBJECT_NAME(@@PROCID));
        -- Roll back first so the log row below is not lost with the failed work.
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        -- Log the error. A failure here must never hide the response from the client.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id,    procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@RequestId,  @ErrProcedure,  @ErrNumber,  @ErrMessage,   @ErrLine,   GETDATE());
        END TRY
        BEGIN CATCH
            -- Informational message only (severity 10): does not raise an error.
            DECLARE @TraceText VARCHAR(36) = CONVERT(VARCHAR(36), @RequestId);
            RAISERROR('Niv_Error_Log insert failed for trace_id %s.', 10, 1, @TraceText) WITH NOWAIT;
        END CATCH
        -- Generic message to the client; the details stay in Niv_Error_Log (find them by request_id).
        SET @StatusCode = 500;
        SET @ErrorCode  = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField = NULL;
        SET @Message    = N'An unexpected error occurred. Please contact support and quote the request id.';
        SET @DataJson   = NULL;
    END CATCH
    -------------------------------------------------------------------------
    -- 5. Build the standard JSON response (success and failure share it)
    -------------------------------------------------------------------------
    IF @ErrorCode IS NOT NULL
    BEGIN
        SET @ErrorJson = (SELECT @ErrorCode  AS code,
                                 @ErrorField AS field
                          FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES);
    END
    SET @Response = (SELECT CAST(CASE WHEN @StatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS success,
                            @StatusCode                                                           AS status_code,
                            @Message                                                              AS message,
                            JSON_QUERY(@DataJson)                                                 AS data,
                            JSON_QUERY(@ErrorJson)                                                AS error,
                            CONVERT(VARCHAR(36), @RequestId)                                      AS [meta.request_id],
                            CONVERT(VARCHAR(19), SYSUTCDATETIME(), 126) + 'Z'                     AS [meta.timestamp]
                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES);
    SELECT @Response AS response;
END
GO
