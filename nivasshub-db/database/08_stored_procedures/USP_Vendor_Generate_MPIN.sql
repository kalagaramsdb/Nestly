/****** Object:  StoredProcedure [dbo].[USP_Vendor_Generate_MPIN]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-10-25
-- Modified:    Venkata Ramana - 2026-10-25 - Full refactor (see Change Log #1 - #15)
-- Modified:    Venkata Ramana - 2026-11-05 - Error logging, regression fixes (see Change Log #16 - #27)
-- Modified:    Venkata Ramana - 2026-11-24 - FCM device token registration, bug fixes (see Change Log #28 - #38)
-- Modified:    Venkata Ramana - 2026-12-03 - FCM upsert keyed on fcm_token (see Change Log #39 - #43)
-- Description: Generates / verifies the vendor (guard) MPIN after a successful
--              OTP verification, issues a new refresh token and registers the
--              device FCM (push notification) token.
--
--              Flow:
--                1. Normalise and validate input parameters (presence and format).
--                2. Validate the session (pending session 'P', not expired).
--                3. Validate that the society is active.
--                4. Validate vendor eligibility (contract, KYC, staff record).
--                5. Load the vendor MPIN record and the latest OTP record.
--                6. The OTP must already be verified (is_used = 1).
--                7. MPIN status 'P' (pending): this is the FIRST-TIME MPIN
--                   generation. Store the encrypted MPIN and activate it.
--                   MPIN status 'A' (active): the supplied MPIN must match
--                   the stored MPIN.
--                8. Issue a new refresh token, activate the session and
--                   return the PLAIN refresh token in the response.
--                9. Register / refresh the device FCM (push notification) token.
--                   The FCM token is the UNIQUE KEY of NIV_FCM_Device_Token_Vendor
--                   (unique index on fcm_token). If the token already exists -
--                   owned by this vendor or by another vendor who used the same
--                   handset / browser before - the row is re-assigned to the
--                   vendor who is logging in now; otherwise a new row is
--                   inserted. This runs INSIDE the same transaction as steps
--                   7 - 8, so login is all-or-nothing.
--               10. Any unexpected database error is written to
--                   dbo.Niv_Error_Log (trace_id = request_id returned to the
--                   client) and a generic HTTP 500 response is returned.
--
-- Parameters:
--   @session_token   VARCHAR(MAX)  Plain session token issued at OTP verification.
--   @ipadd           VARCHAR(100)  Client IP address (IPv4 or IPv6).
--   @dinfo           VARCHAR(100)  Client device information.
--   @mpin            VARCHAR(4)    4 digit numeric MPIN.
--   @fcm_token       VARCHAR(900)  Firebase Cloud Messaging device token.
--   @device_platform VARCHAR(500)  WEB / IOS / ANDROID (case insensitive,
--                                  stored in upper case).
--
-- Tables read / written:
--   NIV_Vendor_Sessions          R/W  Session lookup and activation.
--   Niv_Society_Registrations    R    Society must be active.
--   Niv_Vendor                   R    Vendor contract status.
--   NIV_Vendor_KYC_Documents     R    Vendor KYC status.
--   Niv_Staff_Details            R    Staff record status.
--   NIV_Vendor_MPIN_Details      R/W  MPIN lookup / first time creation.
--   NIV_Guard_Otp_Verifications  R    OTP verified check.
--   NIV_FCM_Device_Token_Vendor  R/W  FCM token insert / re-assign, keyed on fcm_token (unique).
--   Niv_Error_Log                W    Error log (CATCH block only).
--
-- Niv_Error_Log structure (error_log_id is an IDENTITY column):
--   error_log_id    BIGINT            NOT NULL  IDENTITY, primary key
--   trace_id        UNIQUEIDENTIFIER  NOT NULL  Same value as request_id in the response
--   procedure_name  NVARCHAR(200)     NULL      Schema qualified procedure name
--   error_number    INT               NULL      ERROR_NUMBER()
--   error_message   NVARCHAR(4000)    NULL      ERROR_MESSAGE() (8000 bytes)
--   error_line      INT               NULL      ERROR_LINE()
--   created_on      DATETIME          NOT NULL  Time the error was logged
--
-- Returns:     Single row, two columns:
--                status_code  INT            HTTP status code (the API layer
--                                            should use it as the HTTP status).
--                response     NVARCHAR(MAX)  JSON document, see below.
--
--   Success (200):
--   {
--     "success": true,
--     "status_code": 200,
--     "message": "Login successful",
--     "data": {
--       "refresh_token": "101_refresh_9F2A...",
--       "expires_on": "2026-12-04T10:15:30.000"
--     },
--     "error": null,
--     "request_id": "6F9619FF-8B86-D011-B42D-00C04FC964FF",
--     "timestamp": "2026-11-24T10:15:30.000"
--   }
--
--   Failure (example):
--   {
--     "success": false,
--     "status_code": 403,
--     "message": "Invalid MPIN.",
--     "data": null,
--     "error": { "code": "INVALID_MPIN", "field": "mpin" },
--     "request_id": "6F9619FF-8B86-D011-B42D-00C04FC964FF",
--     "timestamp": "2026-11-24T10:15:30.000"
--   }
--
-- HTTP status codes used (each outcome has its own code):
--   200 OK                     Login successful.
--   400 Bad Request            A required parameter is missing
--                              (session_token, ipadd, dinfo, mpin,
--                               fcm_token, device_platform).
--   401 Unauthorized           Session is invalid or expired.
--   403 Forbidden              MPIN does not match, or vendor / KYC / staff
--                              record is not active.
--                              (Wrong MPIN is deliberately not 401, so clients
--                               do not treat it as an expired session and
--                               force a full re-login.)
--   404 Not Found              No MPIN record exists for the vendor.
--   409 Conflict               Session / MPIN row changed concurrently.
--   422 Unprocessable Entity   IP address, MPIN format or device platform is invalid.
--   423 Locked                 Society is not found or not active.
--   428 Precondition Required  OTP has not been verified yet.
--   500 Internal Server Error  Unexpected database error (logged to Niv_Error_Log).
--
-- Change Log:
--   2026-12-03  Venkata Ramana
--     39. BUG   : FCM upsert looked for an existing row by vendorid + device_platform,
--                 but the unique index of NIV_FCM_Device_Token_Vendor is on fcm_token
--                 alone. A second vendor logging in on a handset / browser whose token
--                 was already stored for another vendor found no row of his own, ran the
--                 INSERT and hit the unique index (error 2601 / 2627). The CATCH block
--                 returned HTTP 500 and the session and MPIN changes were rolled back
--                 too. The upsert is now keyed on fcm_token (same rule as
--                 USP_Vendor_Login_Web Revision 7 and USP_Vendor_Generate_MPIN_Web).
--     40. NEW   : An existing token row is re-assigned to the vendor who is logging in
--                 (vendorid, device_platform, dinfo, ipadd, updated_on) and reactivated
--                 (isactive = 'A'). INSERT runs only for a brand-new token. The token
--                 follows the last login on that device.
--     41. NEW   : Other tokens of the same vendor (other devices) are NOT deactivated,
--                 so a login on a laptop does not silence the phone.
--     42. CLEAN : Existence is re-checked with NOT EXISTS after the UPDATE instead of
--                 trusting @@ROWCOUNT (a trigger can change it). updated_on on INSERT
--                 is @Now instead of CAST(0 AS DATETIME) (1900-01-01 made new rows look
--                 stale). Keywords and indentation aligned.
--     43. CLEAN : ALTER changed to CREATE OR ALTER. Header updated: description step 9,
--                 tables read / written, R8 resolved.
--
--   2026-10-25  Venkata Ramana
--     1.  BUG   : Referenced undeclared variable @otp (batch would fail to
--                 compile). Validation now checks @mpin and enforces a
--                 4 digit numeric format.
--     2.  BUG   : "isactive" was not table-qualified in the MPIN lookup.
--     3.  BUG   : MPIN lookup filtered only status 'P', so the 'A' (verify)
--                 branch could never be reached. Lookup now accepts 'P'/'A'.
--     4.  BUG   : 'A' branch updated sessions WHERE isactive = 'A', but the
--                 session is located with isactive = 'P' - zero rows were
--                 updated. Update now targets the same pending session.
--     5.  BUG   : After first-time MPIN creation the MPIN stayed 'P', so it
--                 was re-created on every login. It is now activated ('A').
--     6.  BUG   : UPDATE of session was not limited to the caller's session,
--                 so other pending sessions of the vendor were also activated.
--                 The token match is now part of the UPDATE predicate.
--     7.  BUG   : No response was ever returned. A JSON response is now
--                 produced for every outcome.
--     8.  BUG   : Plain refresh token was cleared and never returned. It is
--                 now returned on HTTP 200 only.
--     9.  BUG   : UPDLOCK / ROWLOCK hints were used without a transaction
--                 (locks released immediately). Work now runs inside an
--                 explicit transaction.
--     10. BUG   : Wrong MPIN returned HTTP 400 (client error in request
--                 syntax). Now 403.
--     11. NEW   : TRY/CATCH with BEGIN TRAN / COMMIT / ROLLBACK, SET XACT_ABORT ON.
--     12. NEW   : Standard JSON envelope (success, status_code, message, data,
--                 error, request_id, timestamp).
--     13. NEW   : Unique, standard HTTP status code per outcome.
--     14. CLEAN : Removed unused variables.
--     15. CLEAN : Corrected misspelt words, consistent keyword casing,
--                 4-space indentation, renamed confusing flag variables.
--
--   2026-11-05  Venkata Ramana
--     16. NEW   : CATCH block now writes ERROR_NUMBER, ERROR_MESSAGE, ERROR_LINE
--                 and the procedure name to dbo.Niv_Error_Log. trace_id is the
--                 same @RequestId returned to the client, so support can
--                 find the log row from the response.
--     17. NEW   : The error log insert has its own TRY/CATCH, so a logging
--                 failure can never hide the original error or break the
--                 HTTP 500 response. It runs after ROLLBACK, so the log row
--                 is not rolled back with the failed transaction.
--     18. NEW   : ERROR_*() values are captured into variables first, then the
--                 transaction is rolled back, then the log is written.
--                 error_message is truncated to 4000 characters and
--                 procedure_name to 200 characters to match the column sizes.
--     19. BUG   : Session lookup (5.1) used @SessionActiveFlag, but the
--                 procedure must find the PENDING session ('P'). A normal login
--                 always failed with 401 SESSION_INVALID. Now @SessionPendingFlag.
--     20. BUG   : Vendor eligibility block used 7 undeclared variables
--                 (@VendorContractPending, @GuardUserType, @KycPendingStatus,
--                 @KycRejectedStatus, @KycDocumentInactiveFlag,
--                 @StaffPendingStatus, @StaffInactiveStatus), so the batch could
--                 not compile. They are now declared in the constants
--                 section. CONFIRM the values against your lookup data.
--     21. BUG   : Society was checked twice (HTTP 423, then a second dead
--                 block with HTTP 403 that could never run). Duplicate
--                 block removed.
--     22. BUG   : Section numbering was broken ("7.2.1" and a reference to
--                 "change #24" that did not exist). Renumbered 5.1 - 5.7.
--     23. BUG   : Session lookup matched refresh_token OR session_token, but the
--                 UPDATE matched only refresh_token, giving a false 409 when the
--                 caller sent the session_token. UPDATE now uses the same
--                 predicate as the lookup.
--     24. BUG   : Society and vendor checks were run after locking nothing and
--                 read the MPIN / OTP tables even when an earlier check had
--                 failed. Each step is now guarded by @StatusCode IS NULL.
--     25. CLEAN : Header response sample updated: vendor_id and society_id are
--                 not returned (they are intentionally commented out in the data
--                 payload). Sample dates corrected.
--     26. CLEAN : Added error variables, table list and Niv_Error_Log structure
--                 to the header. Consistent 4-space indentation maintained.
--     27. CLEAN : Removed repeated lookups (society checked once, one
--                 status variable drives the flow).
--
--   2026-11-24  Venkata Ramana
--     28. NEW   : Added parameters @fcm_token and @device_platform. Both are
--                 trimmed / NULL-safe normalised; @device_platform is upper-cased
--                 and must be WEB, IOS or ANDROID. On successful login the
--                 vendor's FCM token is inserted, or refreshed when an active
--                 row already exists for the same vendor + platform
--                 (dbo.NIV_FCM_Device_Token_Vendor). [Superseded by #39 - #42]
--     29. BUG   : @HttpBadRequest was used in three new validation branches but
--                 never declared, so the batch could not compile. Replaced with
--                 the literal 400 used by every other branch (the procedure
--                 does not use HTTP constants).
--     30. BUG   : The FCM insert / update ran AFTER COMMIT TRANSACTION, outside
--                 the transaction. If it failed, the session and MPIN were
--                 already committed (login half done) while the client received
--                 HTTP 500 and could not tell. The FCM UPDLOCK / HOLDLOCK was
--                 also released immediately (same defect as #9). The block now
--                 runs inside the transaction (new section 5.7), before COMMIT
--                 (now 5.8), so login is all-or-nothing.
--     31. BUG   : New validation branches returned the generic code
--                 VALIDATION_ERROR with message "Process declined. Please try
--                 again.", no error field, and non-Unicode string literals. The
--                 client could not tell which parameter was wrong. Now
--                 MISSING_FCM_TOKEN (field fcm_token) and MISSING_DEVICE_PLATFORM
--                 (field device_platform), with N'' messages, like the other
--                 parameters.
--     32. BUG   : Invalid platform returned HTTP 400 with the message
--                 "Invalid Platform!". A supplied but unsupported value is a
--                 format error, which this procedure reports as 422 (like
--                 MPIN and IP). Now 422 INVALID_DEVICE_PLATFORM with field
--                 device_platform.
--     33. BUG   : NIV_FCM_Device_Token_Vendor was not schema-qualified.
--                 Now dbo.NIV_FCM_Device_Token_Vendor.
--     34. BUG   : FCM block ran inside the "success" branch before
--                 @StatusCode = 200 was set but was not guarded itself; any
--                 future failure code set earlier would still have reached it.
--                 It now has its own "@StatusCode IS NULL" guard (see #24).
--     35. CLEAN : Magic literal 'A' in the FCM statements replaced with the
--                 new constant @FcmActiveFlag.
--     36. CLEAN : Parameter list re-aligned, FCM block indentation fixed
--                 (4 spaces, END/ELSE aligned with its BEGIN).
--     37. CLEAN : Header updated: description / flow (step 9), parameters,
--                 tables read / written (NIV_FCM_Device_Token_Vendor),
--                 HTTP status list (400 / 422 now cover the new parameters),
--                 response sample dates.
--     38. CLEAN : Section 5.7 (commit) renumbered to 5.8; new section 5.7 is
--                 the FCM registration.
--
-- Recommendations (not implemented, need schema / policy decisions):
--   R1. Do not hard-code the passphrase; read it from a secure store
--       (Azure Key Vault / SQL credential / app layer).
--   R2. Add an MPIN attempt counter + lockout (a 4 digit MPIN has only 10,000
--       combinations).
--   R3. Add an expiry / freshness check on the verified OTP record so an old
--       verified OTP cannot be used later to set an MPIN.
--   R4. Prefer SYSUTCDATETIME() / DATETIME2 for all audit and expiry columns.
--   R5. Store a hash (SHA2_256) of the session token in an indexed column
--       instead of decrypting every row to find the session (full scan).
--   R6. BCNF / normalisation (schema level, cannot be done inside the procedure):
--       - Move the status flags ('P','A', contract / KYC / staff statuses)
--         to lookup tables with foreign keys, instead of magic characters.
--       - Keep each fact in one place: the session table should hold only
--         session data; MPIN data only in NIV_Vendor_MPIN_Details; device
--         info / IP in a separate login-history table.
--       - Every determinant must be a key: confirm Vendorid + soc_id are
--         both needed in NIV_Vendor_Sessions (soc_id is determined by Vendorid
--         if a vendor belongs to one society).
--   R7. The procedure requires database compatibility level 130 or higher
--       (STRING_SPLIT, FOR JSON).
--   R8. RESOLVED 2026-12-03: the FCM upsert is keyed on fcm_token (unique index).
--       The token follows the last login on that device, so a shared handset no
--       longer keeps delivering the previous guard's notifications, and a vendor
--       can have several active tokens (one per device). Required: exactly ONE
--       unique index on fcm_token alone (EXEC sp_helpindex on
--       NIV_FCM_Device_Token_Vendor). A unique index on (vendorid, device_platform)
--       would bring the HTTP 500 back.
--   R9. fcm_token is case sensitive in FCM. Consider a binary collation
--       (Latin1_General_100_BIN2) on the column so tokens that differ only by case
--       are not treated as the same token.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Vendor_Generate_MPIN]
    @session_token   VARCHAR(MAX),
    @ipadd           VARCHAR(100),
    @dinfo           VARCHAR(100),
    @mpin            VARCHAR(4),
    @fcm_token       VARCHAR(900),
    @device_platform VARCHAR(500)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;      -- any run-time error dooms the transaction
    -------------------------------------------------------------------------
    -- Configuration / constants
    -------------------------------------------------------------------------
    DECLARE @PassPhrase               VARCHAR(100) = 'KTS';  -- See recommendation R1
    DECLARE @OtpType                  VARCHAR(50)  = 'GL';   -- OTP type: guard login
    DECLARE @OtpIdentifier            VARCHAR(500) = 'M';    -- OTP channel: mobile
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
    DECLARE @StatusCode  INT              = NULL;    -- NULL = no outcome yet, processing continues
    DECLARE @ErrorCode   VARCHAR(50)      = NULL;    -- Machine readable code (client logic)
    DECLARE @ErrorField  VARCHAR(50)      = NULL;    -- Offending parameter, when applicable
    DECLARE @Message     NVARCHAR(500)    = NULL;    -- Human readable message
    DECLARE @DataJson    NVARCHAR(MAX)    = NULL;    -- Payload for the successful outcome
    DECLARE @ErrorJson   NVARCHAR(MAX)    = NULL;    -- Error object built from @ErrorCode / @ErrorField
    DECLARE @Response    NVARCHAR(MAX)    = NULL;    -- Final JSON document
    DECLARE @RequestId   UNIQUEIDENTIFIER = NEWID(); -- Correlation id (also stored as trace_id in Niv_Error_Log)
    DECLARE @Now         DATETIME         = GETDATE();   -- See recommendation R4
    -------------------------------------------------------------------------
    -- Error log variables (filled in the CATCH block only)
    -------------------------------------------------------------------------
    DECLARE @ErrNumber     INT;
    DECLARE @ErrMessage    NVARCHAR(4000);
    DECLARE @ErrLine       INT;
    DECLARE @ErrProcedure  NVARCHAR(200);
    DECLARE @LogFailed     BIT = 0;                  -- 1 = writing to Niv_Error_Log failed
    -------------------------------------------------------------------------
    -- Working variables
    -------------------------------------------------------------------------
    DECLARE @ExpiresOn             DATETIME;
    DECLARE @VendorId              BIGINT;
    DECLARE @SocId                 BIGINT;
    DECLARE @MpinId                BIGINT;
    DECLARE @MpinStatus            CHAR(1);
    DECLARE @StoredMpin            VARCHAR(4);
    DECLARE @OtpId                 BIGINT;
    DECLARE @OtpIsUsed             BIT;
    DECLARE @PlainRefreshToken     VARCHAR(500);
    DECLARE @EncryptedRefreshToken VARBINARY(MAX);
    DECLARE @RowsAffected          INT;
    -- IP validation helpers
    DECLARE @IsValidIP      BIT           = 0;
    DECLARE @ColonCount     INT           = 0;
    DECLARE @DblColonCount  INT;
    DECLARE @V6Left         VARCHAR(500);
    DECLARE @V6Right        VARCHAR(500);
    DECLARE @V6Pos          INT;
    BEGIN TRY
        ---------------------------------------------------------------------
        -- 1. Normalise input (trim, convert NULL to empty string)
        ---------------------------------------------------------------------
        SET @session_token   = LTRIM(RTRIM(ISNULL(@session_token,   '')));
        SET @ipadd           = LTRIM(RTRIM(ISNULL(@ipadd,           '')));
        SET @dinfo           = LTRIM(RTRIM(ISNULL(@dinfo,           '')));
        SET @mpin            = LTRIM(RTRIM(ISNULL(@mpin,            '')));
        SET @fcm_token       = LTRIM(RTRIM(ISNULL(@fcm_token,       '')));
        SET @device_platform = UPPER(LTRIM(RTRIM(ISNULL(@device_platform, ''))));   -- normalised: WEB / IOS / ANDROID
        ---------------------------------------------------------------------
        -- 2. Required parameter validation (HTTP 400)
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
        ELSE IF @fcm_token = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'MISSING_FCM_TOKEN';
            SET @ErrorField = 'fcm_token';
            SET @Message    = N'FCM token is required.';
        END
        ELSE IF @device_platform = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'MISSING_DEVICE_PLATFORM';
            SET @ErrorField = 'device_platform';
            SET @Message    = N'Device platform is required.';
        END
        ELSE IF @device_platform NOT IN ('WEB', 'IOS', 'ANDROID')
        BEGIN
            SET @StatusCode = 422;
            SET @ErrorCode  = 'INVALID_DEVICE_PLATFORM';
            SET @ErrorField = 'device_platform';
            SET @Message    = N'Device platform must be WEB, IOS or ANDROID.';
        END
        ---------------------------------------------------------------------
        -- 3. MPIN format validation (HTTP 422): exactly 4 digits
        ---------------------------------------------------------------------
        IF @StatusCode IS NULL
           AND @mpin NOT LIKE '[0-9][0-9][0-9][0-9]'
        BEGIN
            SET @StatusCode = 422;
            SET @ErrorCode  = 'INVALID_MPIN_FORMAT';
            SET @ErrorField = 'mpin';
            SET @Message    = N'MPIN must be exactly 4 digits.';
        END
        ---------------------------------------------------------------------
        -- 4. IP address format validation (HTTP 422)
        ---------------------------------------------------------------------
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
        ---------------------------------------------------------------------
        -- 5. Business processing (single transaction)
        ---------------------------------------------------------------------
        IF @StatusCode IS NULL
        BEGIN
            BEGIN TRANSACTION;
            -----------------------------------------------------------------
            -- 5.1 Locate the pending, non-expired session (HTTP 401)
            --     Locked so a parallel call cannot activate the same session.
            -----------------------------------------------------------------
            SELECT TOP (1)
                   @VendorId = s.Vendorid,
                   @SocId    = s.soc_id
            FROM   dbo.NIV_Vendor_Sessions AS s WITH (UPDLOCK, ROWLOCK)
            WHERE  s.isactive = @SessionPendingFlag
              AND  (s.expires_on IS NULL OR s.expires_on > @Now)
              AND
              (
                  CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, s.refresh_token)) = @session_token
                  OR
                  CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, s.session_token)) = @session_token
              );
            IF @VendorId IS NULL
            BEGIN
                SET @StatusCode = 401;
                SET @ErrorCode  = 'SESSION_INVALID';
                SET @Message    = N'Session is invalid or has expired. Please login again.';
            END
            -----------------------------------------------------------------
            -- 5.2 Society must be active (HTTP 423)
            -----------------------------------------------------------------
            IF @StatusCode IS NULL
               AND NOT EXISTS (SELECT 1
                               FROM   dbo.Niv_Society_Registrations
                               WHERE  soc_id   = @SocId
                                 AND  isactive = @SocietyActiveFlag)
            BEGIN
                SET @StatusCode = 423;
                SET @ErrorCode  = 'SOCIETY_INACTIVE';
                SET @Message    = N'Society not found or not active.';
            END
            -----------------------------------------------------------------
            -- 5.3 Vendor eligibility (HTTP 403)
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
            -- 5.4 Load MPIN record (pending or active) and the latest OTP
            -----------------------------------------------------------------
            IF @StatusCode IS NULL
            BEGIN
                SELECT TOP (1)
                       @MpinId     = m.vendor_mpin_id,
                       @MpinStatus = m.isactive,
                       @StoredMpin = CONVERT(VARCHAR(4), DECRYPTBYPASSPHRASE(@PassPhrase, m.mpin))
                FROM   dbo.NIV_Vendor_MPIN_Details AS m WITH (UPDLOCK, ROWLOCK)
                WHERE  m.vendorid = @VendorId
                  AND  m.isactive IN (@MpinPendingFlag, @MpinActiveFlag)
                ORDER BY m.vendor_mpin_id DESC;     -- latest record wins
                SELECT TOP (1)
                       @OtpId     = o.otp_id,
                       @OtpIsUsed = ISNULL(o.is_used, 0)
                FROM   dbo.NIV_Guard_Otp_Verifications AS o WITH (UPDLOCK, ROWLOCK)
                WHERE  o.vendor_id  = @VendorId
                  AND  o.otp_type   = @OtpType
                  AND  o.identifier = @OtpIdentifier
                ORDER BY o.otp_id DESC;             -- latest OTP wins
                IF @MpinId IS NULL
                BEGIN
                    SET @StatusCode = 404;
                    SET @ErrorCode  = 'MPIN_NOT_FOUND';
                    SET @Message    = N'MPIN details not found. Please contact support.';
                END
                ELSE IF @OtpId IS NULL OR @OtpIsUsed = 0
                BEGIN
                    SET @StatusCode = 428;
                    SET @ErrorCode  = 'OTP_NOT_VERIFIED';
                    SET @Message    = N'OTP verification is required before setting or using the MPIN.';
                END
            END
            -----------------------------------------------------------------
            -- 5.5 Existing (active) MPIN: supplied MPIN must match (HTTP 403)
            -----------------------------------------------------------------
            IF @StatusCode IS NULL
               AND @MpinStatus = @MpinActiveFlag
               AND ISNULL(@StoredMpin, '') <> @mpin
            BEGIN
                SET @StatusCode = 403;
                SET @ErrorCode  = 'INVALID_MPIN';
                SET @ErrorField = 'mpin';
                SET @Message    = N'Invalid MPIN.';
            END
            -----------------------------------------------------------------
            -- 5.6 Success path: issue refresh token, activate session and
            --     (first time only) store the MPIN
            -----------------------------------------------------------------
            IF @StatusCode IS NULL
            BEGIN
                SET @PlainRefreshToken     = CONCAT(@VendorId, '_refresh_', CONVERT(VARCHAR(64), CRYPT_GEN_RANDOM(32), 2));
                SET @EncryptedRefreshToken = ENCRYPTBYPASSPHRASE(@PassPhrase, @PlainRefreshToken);
                SET @ExpiresOn             = DATEADD(DAY, @SessionDays, @Now);
                -- Activate only the caller's own pending session
                -- (same token predicate as the lookup in 5.1).
                UPDATE dbo.NIV_Vendor_Sessions WITH (ROWLOCK)
                SET    refresh_token   = @EncryptedRefreshToken,
                       device_info     = @dinfo,
                       ipaddress       = @ipadd,
                       lastactivity_On = @Now,
                       expires_on      = @ExpiresOn,
                       isactive        = @SessionActiveFlag
                WHERE  Vendorid = @VendorId
                  AND  soc_id   = @SocId                -- society filter
                  AND  isactive = @SessionPendingFlag
                  AND  (
                           CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, refresh_token)) = @session_token
                           OR
                           CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, session_token)) = @session_token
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
            END
            -----------------------------------------------------------------
            -- 5.7 Register / refresh the FCM device token (inside the
            --     transaction, so a failure rolls back the whole login).
            --     The FCM token identifies a device / handset install, NOT a
            --     user, and NIV_FCM_Device_Token_Vendor has a UNIQUE index on
            --     fcm_token. So the upsert is keyed on the TOKEN: if it already
            --     exists (this vendor, or another vendor who used the same device
            --     before) the row is re-assigned to the vendor logging in now;
            --     INSERT runs only for a brand-new token. Other tokens of this
            --     vendor (other devices) are left untouched (see R8).
            --     UPDLOCK + HOLDLOCK: two parallel logins with the same token
            --     cannot both INSERT.
            -----------------------------------------------------------------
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
                    INSERT INTO dbo.NIV_FCM_Device_Token_Vendor WITH (ROWLOCK)
                           (vendorid,  fcm_token,  device_platform,  dinfo,  ipadd,  isactive,       created_on, updated_on)
                    VALUES (@VendorId, @fcm_token, @device_platform, @dinfo, @ipadd, @FcmActiveFlag, @Now,       @Now);
                END
            END
            -----------------------------------------------------------------
            -- 5.8 Commit on success, roll back on any business failure
            -----------------------------------------------------------------
            IF @StatusCode IS NULL
            BEGIN
                COMMIT TRANSACTION;
                SET @StatusCode = 200;
                SET @Message    = N'Login successful';
                SET @DataJson   = (SELECT --@VendorId                           AS vendor_id,
                                          --@SocId                              AS society_id,
                                          @PlainRefreshToken                  AS refresh_token,
                                          CONVERT(VARCHAR(33), @ExpiresOn, 126) AS expires_on
                                   FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
            END
            ELSE
            BEGIN
                ROLLBACK TRANSACTION;
            END
        END
    END TRY
    BEGIN CATCH
        ---------------------------------------------------------------------
        -- Unexpected error handling
        --   1. Capture the error details first.
        --   2. Roll back any open transaction.
        --   3. Write the error to dbo.Niv_Error_Log (own TRY/CATCH, so a
        --      logging failure never hides the original error).
        --   4. Return a generic HTTP 500 response (no internal details).
        ---------------------------------------------------------------------
        SET @ErrNumber    = ERROR_NUMBER();
        SET @ErrMessage   = LEFT(ERROR_MESSAGE(), 4000);   -- column holds 4000 characters
        SET @ErrLine      = ERROR_LINE();
        SET @ErrProcedure = LEFT(ISNULL(ERROR_PROCEDURE(),
                                        CONCAT(OBJECT_SCHEMA_NAME(@@PROCID), N'.', OBJECT_NAME(@@PROCID))), 200);
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        -- Runs after the rollback, so the log row is kept.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id,    procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@RequestId,  @ErrProcedure,  @ErrNumber,   @ErrMessage,   @ErrLine,   GETDATE());
        END TRY
        BEGIN CATCH
            SET @LogFailed = 1;     -- Logging failed; the client still receives the HTTP 500 response.
        END CATCH
        -- Never leak internal error details to the client; the request_id
        -- lets support find the row in Niv_Error_Log (trace_id).
        SET @StatusCode = 500;
        SET @ErrorCode  = 'INTERNAL_ERROR';
        SET @ErrorField = NULL;
        SET @Message    = N'An unexpected error occurred. Please try again later.';
        SET @DataJson   = NULL;
    END CATCH
    -------------------------------------------------------------------------
    -- 6. Build the JSON response (one standard envelope for every outcome)
    -------------------------------------------------------------------------
    IF @StatusCode <> 200
    BEGIN
        SET @ErrorJson = (SELECT @ErrorCode  AS code,
                                 @ErrorField AS field
                          FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES);
    END
    SET @Response = (SELECT CAST(CASE WHEN @StatusCode = 200 THEN 1 ELSE 0 END AS BIT) AS success,
                            @StatusCode                                                AS status_code,
                            @Message                                                   AS message,
                            JSON_QUERY(@DataJson)                                      AS data,
                            JSON_QUERY(@ErrorJson)                                     AS error,
                            CONVERT(VARCHAR(36), @RequestId)                           AS request_id,
                            CONVERT(VARCHAR(33), @Now, 126)                            AS [timestamp]
                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES);
    SELECT @StatusCode AS status_code,
           @Response   AS response;
END
GO
