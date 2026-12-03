/****** Object:  StoredProcedure [dbo].[USP_Vendor_Login]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  2026-10-25
-- Modified:     Venkata Ramana (2026-10-25) - Full review / refactor / MPIN flow / session token in response
-- Modified:     Venkata Ramana (2026-10-25) - OTP (@Otp) returned in response (data.otp)
-- Modified:     Venkata Ramana (2026-11-04) - Vendor profile (Niv_Staff_Details) must be ACTIVE; pending profile rejected (409)
-- Modified:     Venkata Ramana (2026-11-04) - Vendor KYC must not be pending; own status code 428 / KYC_PENDING
-- Modified:     Venkata Ramana (2026-11-23) - FCM token / device platform parameters + NIV_FCM_Device_Token_Vendor upsert
-- Modified:     Venkata Ramana (2026-11-23) - Bug fixes 27-33 (see change log)
-- Modified:     Venkata Ramana (2026-12-02) - FCM token is the unique key (bug fix 34, HTTP 500 on shared token)
-- Description:  Vendor login step 1 (mobile number based).
--               1. Validates the input (mobile number, country code, IP address, device info,
--                  FCM token, device platform).
--               2. Resolves the vendor by the encrypted phone number + country calling code.
--               3. Checks vendor eligibility (society active, contract valid, action allowed,
--                  vendor profile active, KYC not pending).
--               4. Decides the login stage for the vendor:
--                  a) Active session exists (isactive = 'A')
--                       -> rotates the refresh token, extends expiry, upserts the FCM token.
--                                                                                  (HTTP 200, nextStep = NONE)
--                  b) No active session and OTP NOT yet verified
--                       -> issues an OTP, creates / refreshes a PENDING session
--                          (isactive = 'P') and creates a placeholder MPIN row.   (HTTP 201 / 202, nextStep = VERIFY_OTP)
--                  c) No active session, OTP verified, MPIN not yet created
--                       -> refreshes the pending session.                         (HTTP 203, nextStep = CREATE_MPIN)
--                  d) No active session, OTP verified, MPIN already created
--                       -> refreshes the pending session.                         (HTTP 208, nextStep = ENTER_MPIN)
--               5. Returns a single JSON response envelope carrying ONE token:
--                  - plain session token  when a NEW row was INSERTed into NIV_Vendor_Sessions
--                  - refresh token        on every other (UPDATE) path
--
-- Parameters:   @uname           - Vendor mobile number (digits only, length per country master)
--               @contcode        - Country calling code (e.g. '+91', as stored in Niv_Country_List)
--               @ipadd           - Client IP address (IPv4 or IPv6, max 45 characters)
--               @dinfo           - Client device information
--               @fcm_token       - Firebase Cloud Messaging device token (push notifications)
--               @device_platform - 'WEB' | 'IOS' | 'ANDROID' (case-insensitive, stored upper-case)
--
-- Returns:      Single-row, single-column JSON (FOR JSON PATH, WITHOUT_ARRAY_WRAPPER):
--               {
--                 "success"   : true | false,
--                 "statusCode": 200 | 201 | 202 | 203 | 208 | 400 | 402 | 403 | 404 | 409 | 412 | 422 | 423 | 428 | 429 | 500,
--                 "errorCode" : null | "VALIDATION_ERROR" | "VENDOR_NOT_FOUND" | "PROFILE_PENDING" | "KYC_PENDING" | ...,
--                 "message"   : "Human readable message",
--                 "data"      : null | {
--                                  "sessionToken"       : "<plain session token>",   (ONLY when a session row was INSERTed)
--                                  "refreshToken"       : "<plain refresh token>",   (ONLY when an existing session row was UPDATEd)
--                                  "sessionStatus"      : "CREATED" | "PENDING" | "REFRESHED",
--                                  "nextStep"           : "VERIFY_OTP" | "CREATE_MPIN" | "ENTER_MPIN" | "NONE",
--                                  "otpRequired"        : true | false,
--                                  "otpExpiresInSeconds": 300,            (only when an OTP was issued)
--                                  "sessionExpiresOn"   : "2026-11-04T10:15:30.123",
--                                  "otp"                : "123456"        (whenever an OTP was issued; controlled by @ReturnOtpInResponse)
--                               },
--                 "timestamp" : "2026-10-25T10:15:30.123Z"   (UTC, ISO-8601)
--               }
--
-- HTTP status codes used (ONE UNIQUE CODE PER OUTCOME; mapped by the API layer).
--               The numbers are declared once in the "HTTP status code map" block below,
--               so they can be changed in a single place. errorCode stays the machine-readable
--               discriminator inside a step.
--
--               Step                                   Outcome                              Code
--               -------------------------------------  -----------------------------------  ----
--               3. Mandatory fields                     Mobile / country / IP / device /
--                                                       FCM token / platform missing or
--                                                       platform not WEB / IOS / ANDROID     400 Bad Request
--               4. Country code / mobile validation     Invalid country code or mobile       422 Unprocessable Content
--               5. IP address validation                Invalid IP address                   412 Precondition Failed
--               6. Vendor lookup                        Vendor not found                     404 Not Found
--               6. Eligibility                          Society not active                   403 Forbidden
--               6. Eligibility                          Contract expired                     402 Payment Required
--               6. Eligibility                          Action not allowed (status 'N')      423 Locked
--               6. Vendor profile                       No staff profile / profile in a
--                                                       status other than 'A' or 'P'         423 Locked
--               6. Vendor profile                       Profile pending approval ('P')       409 Conflict
--               6. Vendor KYC                           KYC document pending                 428 Precondition Required
--               7. OTP guard                            OTP rate limited                     429 Too Many Requests
--               7. Active session                       Login complete, tokens rotated       200 OK
--               7. New pending session                  Session created, OTP issued         201 Created
--               7. Existing pending session             OTP re-issued                        202 Accepted
--               7. OTP verified, MPIN not created       Client must create MPIN              203 Non-Authoritative Information
--               7. OTP verified, MPIN created           Client must enter MPIN               208 Already Reported
--               Any                                     Unexpected database error            500 Internal Server Error
--
--               NOTE: 203 and 208 are used only because every success outcome needs its own
--               2xx code; their literal HTTP meaning is a stretch. 204 / 205 / 206 are
--               deliberately avoided (204 / 205 cannot carry a body, 206 implies Range).
--               Clients should branch on data.nextStep as well, not on the status code alone.
--
-- Session status values (NIV_Vendor_Sessions.isactive):
--               'P' = Pending (OTP / MPIN step not completed), 'A' = Active
-- MPIN status values (NIV_Vendor_MPIN_Details.isactive):
--               'P' = Pending (placeholder 'N.A.' stored), 'A' = Active (real MPIN set)
-- Staff profile status values (Niv_Staff_Details.status):
--               'P' = Pending approval, 'A' = Active  (ASSUMPTION: confirm 'A' against real data)
-- FCM token table (NIV_FCM_Device_Token_Vendor):
--               The FCM token identifies a device / browser install, NOT a user, and the table has a
--               UNIQUE index on fcm_token (IX_NIV_FCM_Device_Token_Vendor). One row per token;
--               the row belongs to the vendor who logged in last on that device.
--               isactive: 'A' = Active.
--               Production check: that unique index on fcm_token must be the ONLY unique index of the
--               table (a unique index on vendorid + device_platform would bring the HTTP 500 back).
--
-- Change log:
--   2026-12-02  Venkata Ramana
--     BUG FIX
--       34. HTTP 500 "Violation of UNIQUE KEY constraint IX_NIV_FCM_Device_Token_Vendor" when a
--           second vendor logged in with an FCM token that already existed (same browser / device
--           used by another vendor before). The upsert looked for an existing row by
--           vendor + platform; vendor B had none, so the INSERT ran and hit the unique index on
--           fcm_token. The upsert is now keyed on the TOKEN: UPDATE ... WHERE fcm_token = @fcm_token
--           first (re-assigns the row to the vendor logging in now, reactivates it, refreshes
--           platform / device info); INSERT only when the token does not exist yet. The existence
--           check re-reads the table instead of relying on @@ROWCOUNT (a trigger can change it).
--           Other tokens of the same vendor (other devices) are left untouched.
--           updated_on is set to @Now on INSERT instead of CAST(0 AS DATETIME) (a 1900 date looks
--           like "never updated").
--           NOTE: the same pattern is used in USP_Vendor_Generate_MPIN and
--           USP_Vendor_Generate_MPIN_Web - those must get the same fix.
--   2026-11-23  Venkata Ramana
--     NEW
--       27. @fcm_token and @device_platform parameters added. Both are mandatory (400);
--           @device_platform must be WEB / IOS / ANDROID. On the ACTIVE-session path the
--           token is upserted into NIV_FCM_Device_Token_Vendor.
--   2026-11-23  Review (bug fixes)
--     BUG FIX
--       28. Procedure was declared "ALTER PROCEDURE" although the change log promises
--           CREATE OR ALTER; the script failed on a database where the procedure did not
--           exist yet. Now CREATE OR ALTER.
--       29. FCM upsert read NIV_FCM_Device_Token_Vendor with NOLOCK inside the transaction
--           (dirty read -> two concurrent logins both saw "no row" and inserted duplicate
--           active rows). Now UPDLOCK, HOLDLOCK.
--       30. @device_platform was compared case-sensitively on case-sensitive collations
--           ('android' rejected) and stored as sent. It is now UPPER()-normalised before
--           validation, so the stored value is always WEB / IOS / ANDROID.
--       31. OTP rate-limit path ROLLED BACK the transaction, which also undid the attempt
--           counter written by usp_generate_otp_guard - so the rate limit could never trip.
--           Nothing else has been written on that path, so it now COMMITS (the 429 is still
--           returned to the client).
--       32. IPv6 validator accepted malformed addresses with a single leading / trailing colon
--           next to "::" (e.g. ':1::2', '1::2:') because empty split parts were ignored.
--           Left half may no longer start with ':' and right half may no longer end with ':'.
--       33. Cleanup: @ExpiresOn was initialised with a hard-coded 10 days (ignored
--           @SessionDays) and unused @MpinStatus removed from the output variables
--           (assigned but never read). Header / parameter documentation updated.
--     OPEN SECURITY / DESIGN POINTS (not changed - need a decision, see review notes)
--       A. The FCM upsert runs on the unauthenticated active-session path (7a): anyone who
--          knows a vendor's mobile number can overwrite that vendor's push token with their own.
--          Register the FCM token after MPIN verification instead.
--       B. Session lookup does not check expires_on, so an expired 'A' session is refreshed
--          forever.
--       C. OTP verification is "any is_used = 1 row, ever": after the first verification the
--          vendor is never asked for an OTP again.
--   2026-11-04  Venkata Ramana
--     NEW
--       26. KYC check (step 6b): login is rejected while the vendor has a KYC document with
--           status = 'P' and is_active = 'N' for the society. Returned as 428 KYC_PENDING
--           (previously drafted as 423 ACTION_NOT_ALLOWED) so the client can show a proper
--           KYC message. Runs before step 7: no OTP, session or MPIN placeholder is created.
--     BUG FIX
--       25. The staff profile check was "NOT EXISTS (... status = 'P' ...)", i.e. it rejected
--           the login only when NO pending profile existed. A vendor with a PENDING profile
--           therefore passed the check and received an OTP / session (HTTP 202). The check now
--           reads the profile status and:
--             - no staff_type = 'G' row for the vendor / society  -> 423 ACTION_NOT_ALLOWED
--             - status = 'P'                                       -> 409 PROFILE_PENDING
--             - any status other than 'A'                          -> 423 ACTION_NOT_ALLOWED
--             - status = 'A'                                       -> login continues
--           Because the check runs before step 7, a pending vendor no longer gets an OTP,
--           a session row or a placeholder MPIN row.
--   2026-10-25  Venkata Ramana
--     BUG FIXES
--       1.  INSERT into NIV_Vendor_Sessions listed created_on / lastactivity_On twice and had
--           13 columns vs 11 values -> statement could never run. Column list corrected.
--       2.  Contract-expiry check was inverted (contract_end > GETDATE() rejected ACTIVE
--           contracts). Now rejects only when contract_end < GETDATE(); NULL = no end date.
--       3.  Refresh token was generated BEFORE @VendorId was resolved, so every token began
--           with "0_refresh_". Token generation moved after the vendor lookup.
--       4.  session_token and refresh_token were the same value. Separate tokens are generated.
--       5.  device_info and ipaddress were saved on UPDATE but never on INSERT. Added to INSERT.
--       6.  Session UPDATE filtered only by Vendorid; soc_id added so another society's
--           session cannot be touched. lastactivity_On is now refreshed too.
--       7.  Mobile number was only length-checked; now also digits-only.
--       8.  IP length guard added (max 45 chars = longest valid textual IPv6).
--       9.  OTP result was ignored; a NULL OTP (guard refused) is now returned as HTTP 429.
--      10.  Session existence check used NOLOCK (dirty read -> duplicate sessions on concurrent
--           logins). Now read inside the transaction with UPDLOCK, HOLDLOCK.
--      11.  Procedure returned no result at all; now returns a JSON response envelope.
--      12.  SYNTAX ERROR: "updated_by = where ..." in the MPIN UPDATE (value missing). Fixed.
--      13.  Status code / message were overwritten after the branches ran, so OTP and
--           rate-limit responses were lost. Each branch now sets its own response once.
--      14.  The "else if" (pending MPIN) branch never COMMITTED its transaction. Now there is
--           ONE commit / rollback point.
--      15.  Placeholder MPIN was stored as 'N.A.' but compared with '' (never matched).
--           Now compared against the same placeholder constant.
--      16.  A new session row AND a new MPIN row were inserted on every login attempt while a
--           pending session existed (duplicates). Now an existing pending session / MPIN row
--           is reused (upsert pattern).
--      17.  @vmpin was VARCHAR(10); decrypted value could be truncated. The MPIN is no longer
--           copied into a variable at all - only a bit flag (@IsMpinSet) is derived.
--      18.  @Otp was returned in the response while the comment said it is never returned.
--           Now controlled by @ReturnOtpInResponse.
--      19.  Active-session branch did not rotate any token. It now rotates the refresh token.
--     NEW
--      20.  Token in the response depends on the DB operation:
--             INSERT into NIV_Vendor_Sessions -> plain SESSION token  (data.sessionToken)
--             UPDATE of an existing session   -> plain REFRESH token  (data.refreshToken)
--      21.  data.nextStep tells the client which screen to show.
--      22.  Unique HTTP status code per step / outcome; codes declared once in the
--           "HTTP status code map" block.
--      23.  Placeholder MPIN: IF @MpinId = 0 -> INSERT placeholder row, ELSE -> UPDATE the
--           existing pending MPIN row.
--      24.  @ReturnOtpInResponse defaults to 1 so data.otp carries @Otp whenever an OTP is
--           issued. SECURITY: returning the OTP in the login response defeats OTP
--           verification. Set to 0 before deploying to production.
--     STRUCTURE
--           CREATE OR ALTER, SET XACT_ABORT ON, TRY/CATCH, BEGIN TRAN / COMMIT TRAN,
--           single exit point, PascalCase variables, NOLOCK kept only for static master data.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Vendor_Login]
    @uname           VARCHAR(20),
    @contcode        VARCHAR(20)  = '',
    @ipadd           VARCHAR(500),
    @dinfo           VARCHAR(500),
    @fcm_token       VARCHAR(900),
    @device_platform VARCHAR(500)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;      -- Any run-time error rolls back the open transaction automatically
    ---------------------------------------------------------------------------
    -- 1. Variable declarations
    ---------------------------------------------------------------------------
    -- Response variables (populated once, emitted once at the end)
    DECLARE @StatusCode INT           = NULL;   -- NULL = no error / outcome yet
    DECLARE @ErrorCode  VARCHAR(50)   = NULL;   -- Machine readable error identifier
    DECLARE @Message    VARCHAR(500)  = NULL;   -- Human readable message
    DECLARE @DataJson   NVARCHAR(MAX) = NULL;   -- Payload for successful responses
    -- HTTP status code map (one unique code per outcome - change the numbers here only)
    DECLARE @HttpOk                 INT = 200;   -- Active session: login complete, tokens rotated
    DECLARE @HttpCreated            INT = 201;   -- New pending session created, OTP issued
    DECLARE @HttpAccepted           INT = 202;   -- Pending session reused, OTP re-issued
    DECLARE @HttpMpinCreateRequired INT = 203;   -- OTP verified, MPIN must be created
    DECLARE @HttpMpinEntryRequired  INT = 208;   -- OTP verified, MPIN must be entered
    DECLARE @HttpBadRequest         INT = 400;   -- Mandatory field missing
    DECLARE @HttpContractExpired    INT = 402;   -- Vendor contract expired
    DECLARE @HttpForbidden          INT = 403;   -- Vendor society not active
    DECLARE @HttpNotFound           INT = 404;   -- Vendor not found
    DECLARE @HttpProfileNotActive   INT = 409;   -- Vendor profile pending approval
    DECLARE @HttpInvalidIp          INT = 412;   -- Invalid IP address
    DECLARE @HttpInvalidInput       INT = 422;   -- Invalid country code / mobile number
    DECLARE @HttpActionNotAllowed   INT = 423;   -- Vendor action not allowed
    DECLARE @HttpKycPending         INT = 428;   -- Vendor KYC pending
    DECLARE @HttpTooManyRequests    INT = 429;   -- OTP guard refused to issue an OTP
    DECLARE @HttpInternalError      INT = 500;   -- Unexpected database error
    -- Security
    -- NOTE: Hard-coded pass phrase kept for backward compatibility with existing encrypted data.
    --       Move to a certificate / symmetric key / Azure Key Vault when possible.
    DECLARE @PassPhrase        VARCHAR(100) = 'KTS';
    DECLARE @MpinPlaceholder   VARCHAR(10)  = 'N.A.';   -- Stored in mpin until the vendor creates a real MPIN
    DECLARE @ReturnOtpInResponse BIT        = 1;        -- 1 = return @Otp in data.otp. TESTING ONLY - set to 0 for production.
    -- Country / mobile validation
    DECLARE @MobileMinLen INT;
    DECLARE @MobileMaxLen INT;
    -- IP validation
    DECLARE @IsValidIP     BIT = 0;
    DECLARE @ColonCount    INT = 0;
    DECLARE @DblColonCount INT;
    DECLARE @V6Left        VARCHAR(500);
    DECLARE @V6Right       VARCHAR(500);
    DECLARE @V6Pos         INT;
    -- Vendor details
    DECLARE @VendorId       BIGINT   = 0;
    DECLARE @SocietyId      BIGINT   = 0;
    DECLARE @ContractStatus VARCHAR(10);
    DECLARE @ContractEnd    DATETIME;
    DECLARE @StaffStatus    VARCHAR(10) = NULL;   -- Niv_Staff_Details.status ('A' active, 'P' pending)
    -- MPIN details
    DECLARE @MpinId     BIGINT = 0;
    DECLARE @IsMpinSet  BIT    = 0;
    -- Tokens
    DECLARE @PlainSessionToken      VARCHAR(500);
    DECLARE @PlainRefreshToken      VARCHAR(500);
    DECLARE @EncryptedSessionToken  VARBINARY(MAX);
    DECLARE @EncryptedRefreshToken  VARBINARY(MAX);
    -- Session / OTP
    DECLARE @Now              DATETIME     = GETDATE();   -- NOTE: prefer SYSUTCDATETIME() for new tables
    DECLARE @SessionDays      INT          = 10;          -- Session validity in days
    DECLARE @ExpiresOn        DATETIME     = NULL;        -- Set in step 7 from @SessionDays
    DECLARE @SessionStatus    CHAR(1)      = NULL;        -- NULL = none, 'A' = active, 'P' = pending
    DECLARE @SessionCreated   BIT          = 0;
    DECLARE @IsOtpVerified    BIT          = 0;
    DECLARE @Otp              VARCHAR(10)  = NULL;
    DECLARE @OtpTtlSec        INT          = 300;         -- OTP valid for 5 minutes
    DECLARE @OtpType          VARCHAR(50)  = 'GL';        -- OTP type: login
    DECLARE @OtpIdentifier    VARCHAR(500) = 'M';         -- Identifier type: mobile
    -- Response payload helpers
    DECLARE @SessionState VARCHAR(20) = NULL;   -- CREATED | PENDING | REFRESHED
    DECLARE @NextStep     VARCHAR(20) = NULL;   -- VERIFY_OTP | CREATE_MPIN | ENTER_MPIN | NONE
    BEGIN TRY
        ---------------------------------------------------------------------------
        -- 2. Sanitise input (trim, convert NULL to empty string)
        ---------------------------------------------------------------------------
        SET @uname           = LTRIM(RTRIM(ISNULL(@uname,           '')));
        SET @contcode        = LTRIM(RTRIM(ISNULL(@contcode,        '')));
        SET @ipadd           = LTRIM(RTRIM(ISNULL(@ipadd,           '')));
        SET @dinfo           = LTRIM(RTRIM(ISNULL(@dinfo,           '')));
        SET @fcm_token       = LTRIM(RTRIM(ISNULL(@fcm_token,       '')));
        SET @device_platform = UPPER(LTRIM(RTRIM(ISNULL(@device_platform, ''))));   -- normalised: WEB / IOS / ANDROID
        ---------------------------------------------------------------------------
        -- 3. Mandatory field validation (HTTP 400)
        ---------------------------------------------------------------------------
        IF @uname = ''
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @Message    = 'Please enter your mobile number.';
        END
        ELSE IF @contcode = ''
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @Message    = 'Please enter the country code.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @Message    = 'Process declined. IP address is required.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @Message    = 'Process declined. Device information is required.';
        END
        ELSE IF @fcm_token = ''
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @Message    = 'Process declined. Please try again.';
        END
        ELSE IF @device_platform = ''
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @Message    = 'Process declined. Please try again.';
        END
        ELSE IF @device_platform NOT IN ('WEB', 'IOS', 'ANDROID')
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @Message    = 'Invalid Platform!';
        END
        ---------------------------------------------------------------------------
        -- 4. Country code and mobile number validation (HTTP 422)
        ---------------------------------------------------------------------------
        IF @StatusCode IS NULL
        BEGIN
            SELECT
                @MobileMinLen = MobileMinLength,
                @MobileMaxLen = MobileMaxLength
            FROM Niv_Country_List WITH (NOLOCK)             -- Static master data: dirty read is acceptable
            WHERE country_calling_code = @contcode
              AND status = 'A';
            IF @MobileMinLen IS NULL OR @MobileMaxLen IS NULL
            BEGIN
                SET @StatusCode = @HttpInvalidInput;
                SET @ErrorCode  = 'INVALID_COUNTRY_CODE';
                SET @Message    = 'Please enter a valid country code.';
            END
            ELSE IF @uname LIKE '%[^0-9]%'                  -- digits only
                 OR LEN(@uname) NOT BETWEEN @MobileMinLen AND @MobileMaxLen
            BEGIN
                SET @StatusCode = @HttpInvalidInput;
                SET @ErrorCode  = 'INVALID_MOBILE_NUMBER';
                SET @Message    = 'Please enter a valid mobile number.';
            END
        END
        ---------------------------------------------------------------------------
        -- 5. IP address validation (IPv4 / IPv6) (HTTP 412)
        --    Requires database compatibility level >= 130 (STRING_SPLIT).
        --    IPv4-mapped IPv6 (e.g. ::ffff:1.2.3.4) is intentionally NOT accepted.
        ---------------------------------------------------------------------------
        IF @StatusCode IS NULL
        BEGIN
            SET @ColonCount = LEN(@ipadd) - LEN(REPLACE(@ipadd, ':', ''));
            -- Longest valid textual IPv6 is 45 characters; anything longer is invalid
            IF LEN(@ipadd) <= 45
            BEGIN
                IF @ipadd LIKE '%.%' AND @ColonCount = 0
                BEGIN
                    -----------------------------------------------------------
                    -- Candidate IPv4: dotted-quad, each octet 0-255, no
                    -- leading zeros, exactly 4 octets.
                    -----------------------------------------------------------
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
                        SET @IsValidIP = 1;
                    END
                END
                ELSE IF @ColonCount >= 2 AND @ipadd NOT LIKE '%.%'
                BEGIN
                    -----------------------------------------------------------
                    -- Candidate IPv6: only hex digits and colons, at most one
                    -- "::" compression, each group 1-4 hex chars, exactly 8
                    -- groups when uncompressed or <= 7 explicit groups when
                    -- compressed.
                    -----------------------------------------------------------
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
                            -- FIX 32: a half may not start (left) / end (right) with a lone ':'
                            IF @V6Left  NOT LIKE '%:'
                               AND @V6Left  NOT LIKE ':%'
                               AND @V6Right NOT LIKE ':%'
                               AND @V6Right NOT LIKE '%:'
                               AND (
                                      ISNULL((SELECT COUNT(*) FROM STRING_SPLIT(@V6Left,  ':') s WHERE s.value <> ''), 0)
                                    + ISNULL((SELECT COUNT(*) FROM STRING_SPLIT(@V6Right, ':') s WHERE s.value <> ''), 0)
                                   ) <= 7
                               AND NOT EXISTS (
                                       SELECT 1 FROM STRING_SPLIT(@V6Left, ':') s
                                       WHERE s.value <> ''
                                         AND (LEN(s.value) > 4 OR s.value LIKE '%[^0-9A-Fa-f]%')
                                   )
                               AND NOT EXISTS (
                                       SELECT 1 FROM STRING_SPLIT(@V6Right, ':') s
                                       WHERE s.value <> ''
                                         AND (LEN(s.value) > 4 OR s.value LIKE '%[^0-9A-Fa-f]%')
                                   )
                            BEGIN
                                SET @IsValidIP = 1;
                            END
                        END
                        ELSE IF @DblColonCount = 0
                        BEGIN
                            -- Full form: exactly 8 groups of 1-4 hex characters
                            IF @ipadd NOT LIKE ':%'
                               AND @ipadd NOT LIKE '%:'
                               AND (SELECT COUNT(*) FROM STRING_SPLIT(@ipadd, ':')) = 8
                               AND NOT EXISTS (
                                       SELECT 1 FROM STRING_SPLIT(@ipadd, ':') s
                                       WHERE LEN(s.value) = 0
                                          OR LEN(s.value) > 4
                                          OR s.value LIKE '%[^0-9A-Fa-f]%'
                                   )
                            BEGIN
                                SET @IsValidIP = 1;
                            END
                        END
                        -- @DblColonCount > 1 falls through as invalid: more than one
                        -- "::" is not a legal IPv6 compression.
                    END
                END
            END
            IF @IsValidIP = 0
            BEGIN
                SET @StatusCode = @HttpInvalidIp;
                SET @ErrorCode  = 'INVALID_IP_ADDRESS';
                SET @Message    = 'Request declined. Invalid IP address.';
            END
        END
        ---------------------------------------------------------------------------
        -- 6. Vendor lookup and eligibility checks (HTTP 404 / 403 / 402 / 423 / 409 / 428)
        --    PERFORMANCE NOTE: DECRYPTBYPASSPHRASE on every row forces a table scan.
        --    Recommended: add a persisted, indexed phone hash column
        --    (e.g. HASHBYTES('SHA2_256', country_code + phone)) and search on that.
        ---------------------------------------------------------------------------
        IF @StatusCode IS NULL
        BEGIN
            SELECT TOP (1)
                @VendorId       = v.vendor_id,
                @SocietyId      = v.society_id,
                @ContractEnd    = v.contract_end,
                @ContractStatus = v.contract_status
            FROM Niv_Vendor v WITH (NOLOCK)
            WHERE CONVERT(VARCHAR(50), DECRYPTBYPASSPHRASE(@PassPhrase, v.phone)) = @uname
              AND v.cont_code = @contcode
            ORDER BY v.vendor_id;       -- Deterministic if duplicates exist (add a UNIQUE index to prevent this)
            IF @VendorId = 0
            BEGIN
                SET @StatusCode = @HttpNotFound;
                SET @ErrorCode  = 'VENDOR_NOT_FOUND';
                SET @Message    = 'Vendor not found.';
            END
            ELSE IF NOT EXISTS (
                        SELECT 1
                        FROM Niv_Society_Registrations WITH (NOLOCK)
                        WHERE soc_id   = @SocietyId
                          AND isactive = 'A'
                    )
            BEGIN
                SET @StatusCode = @HttpForbidden;
                SET @ErrorCode  = 'SOCIETY_INACTIVE';
                SET @Message    = 'Vendor society is not in active state.';
            END
            ELSE IF @ContractEnd IS NOT NULL AND @ContractEnd < @Now
            BEGIN
                SET @StatusCode = @HttpContractExpired;
                SET @ErrorCode  = 'CONTRACT_EXPIRED';
                SET @Message    = 'Vendor contract has expired.';
            END
            ELSE IF @ContractStatus = 'N'
            BEGIN
                SET @StatusCode = @HttpActionNotAllowed;
                SET @ErrorCode  = 'ACTION_NOT_ALLOWED';
                SET @Message    = 'This action is not allowed for this vendor.';
            END
        END
        ---------------------------------------------------------------------------
        -- 6a. Vendor profile (staff details) must be ACTIVE
        --     'P' (pending approval) is rejected with its own code so the client can
        --     show a proper message. Runs BEFORE step 7, so a pending vendor gets no
        --     OTP, no session row and no placeholder MPIN row.
        ---------------------------------------------------------------------------
        IF @StatusCode IS NULL
        BEGIN
            SELECT TOP (1)
                @StaffStatus = status
            FROM Niv_Staff_Details WITH (NOLOCK)
            WHERE vendor_id  = @VendorId
              AND soc_id     = @SocietyId
              AND staff_type = 'G'
            ORDER BY CASE WHEN status = 'A' THEN 0 ELSE 1 END;   -- an active row wins if several exist
            IF @StaffStatus IS NULL
            BEGIN
                SET @StatusCode = @HttpActionNotAllowed;
                SET @ErrorCode  = 'ACTION_NOT_ALLOWED';
                SET @Message    = 'This action is not allowed for this vendor.';
            END
            ELSE IF @StaffStatus = 'P'
            BEGIN
                SET @StatusCode = @HttpProfileNotActive;
                SET @ErrorCode  = 'PROFILE_PENDING';
                SET @Message    = 'Your profile is pending approval. Please try again after it is activated.';
            END
            ELSE IF @StaffStatus <> 'A'
            BEGIN
                SET @StatusCode = @HttpActionNotAllowed;
                SET @ErrorCode  = 'ACTION_NOT_ALLOWED';
                SET @Message    = 'This action is not allowed for this vendor.';
            END
        END
        ---------------------------------------------------------------------------
        -- 6b. Vendor KYC must not be pending
        ---------------------------------------------------------------------------
        IF @StatusCode IS NULL
           AND EXISTS (
                   SELECT 1
                   FROM NIV_Vendor_KYC_Documents WITH (NOLOCK)
                   WHERE vendorid  = @VendorId
                     AND soc_id    = @SocietyId
                     AND status    = 'P'
                     AND is_active = 'N'
               )
        BEGIN
            SET @StatusCode = @HttpKycPending;
            SET @ErrorCode  = 'KYC_PENDING';
            SET @Message    = 'Your KYC is pending approval. Please try again after it is approved.';
        END
        ---------------------------------------------------------------------------
        -- 7. Create / refresh the session (single transaction, single commit point)
        ---------------------------------------------------------------------------
        IF @StatusCode IS NULL
        BEGIN
            -- Tokens are generated only now, when @VendorId is known
            SET @PlainSessionToken     = CONCAT(@VendorId, '_session_', CONVERT(VARCHAR(64), CRYPT_GEN_RANDOM(32), 2));
            SET @PlainRefreshToken     = CONCAT(@VendorId, '_refresh_', CONVERT(VARCHAR(64), CRYPT_GEN_RANDOM(32), 2));
            SET @EncryptedSessionToken = EncryptByPassPhrase(@PassPhrase, @PlainSessionToken);
            SET @EncryptedRefreshToken = EncryptByPassPhrase(@PassPhrase, @PlainRefreshToken);
            SET @ExpiresOn             = DATEADD(DAY, @SessionDays, @Now);
            BEGIN TRANSACTION;
                -- UPDLOCK + HOLDLOCK serialises concurrent logins of the same vendor,
                -- preventing duplicate sessions. Active ('A') wins over pending ('P').
                SELECT TOP (1)
                    @SessionStatus = isactive
                FROM NIV_Vendor_Sessions WITH (UPDLOCK, HOLDLOCK)
                WHERE Vendorid = @VendorId
                  AND soc_id   = @SocietyId
                  AND isactive IN ('A', 'P')
                ORDER BY CASE WHEN isactive = 'A' THEN 0 ELSE 1 END,
                         created_on DESC;
                IF @SessionStatus = 'A'
                BEGIN
                    -------------------------------------------------------
                    -- 7a. Active session exists: rotate refresh token, extend expiry
                    -- SECURITY REVIEW: this rotates the refresh token without OTP / MPIN
                    -- verification, so anyone knowing the mobile number can invalidate a valid
                    -- session AND receives a working refresh token. Strongly consider
                    -- requiring MPIN / OTP before returning a token here.
                    -- The FCM upsert below shares the same weakness (open point A in the
                    -- change log): register the FCM token after MPIN verification instead.
                    -------------------------------------------------------
                    UPDATE NIV_Vendor_Sessions WITH (ROWLOCK)
                    SET refresh_token   = @EncryptedRefreshToken,
                        device_info     = @dinfo,
                        ipaddress       = @ipadd,
                        lastactivity_On = @Now,
                        expires_on      = @ExpiresOn
                    WHERE Vendorid = @VendorId
                      AND soc_id   = @SocietyId
                      AND isactive = 'A';
                    -- FCM token upsert (FIX 34). The FCM token identifies a device / browser install,
                    -- NOT a user, and the table has a UNIQUE index on fcm_token. So the upsert is keyed
                    -- on the TOKEN: if it already exists (this vendor, or another vendor who used the
                    -- same device before) the row is re-assigned to the vendor logging in now; INSERT
                    -- runs only for a brand-new token. Other tokens of this vendor (other devices)
                    -- are left untouched.
                    -- UPDLOCK, HOLDLOCK (not NOLOCK) so concurrent logins cannot both insert.
                    UPDATE NIV_FCM_Device_Token_Vendor WITH (UPDLOCK, HOLDLOCK)
                    SET vendorid        = @VendorId,
                        device_platform = @device_platform,
                        dinfo           = @dinfo,
                        ipadd           = @ipadd,
                        isactive        = 'A',
                        updated_on      = @Now
                    WHERE fcm_token = @fcm_token;
                    -- Re-check the table instead of trusting @@ROWCOUNT (a trigger can change it)
                    IF NOT EXISTS (
                           SELECT 1
                           FROM NIV_FCM_Device_Token_Vendor WITH (UPDLOCK, HOLDLOCK)
                           WHERE fcm_token = @fcm_token
                       )
                    BEGIN
                        INSERT INTO NIV_FCM_Device_Token_Vendor WITH (ROWLOCK)
                            (vendorid, fcm_token, device_platform, dinfo, ipadd, isactive, created_on, updated_on)
                        VALUES
                            (@VendorId, @fcm_token, @device_platform, @dinfo, @ipadd, 'A', @Now, @Now);
                    END
                    SET @StatusCode   = @HttpOk;
                    SET @Message      = 'Valid Vendor.';
                    SET @SessionState = 'REFRESHED';
                    SET @NextStep     = 'NONE';
                END
                ELSE
                BEGIN
                    -------------------------------------------------------
                    -- 7b. No active session: read OTP and MPIN state
                    -------------------------------------------------------
                    IF EXISTS (
                           SELECT 1
                           FROM NIV_Guard_Otp_Verifications
                           WHERE vendor_id  = @VendorId
                             AND otp_type   = @OtpType
                             AND identifier = @OtpIdentifier
                             AND is_used    = 1
                       )
                        SET @IsOtpVerified = 1;
                    -- ASSUMPTION / OPEN POINT C: a used OTP is permanent proof of verification.
                    -- If the table has a created / used timestamp, add a validity window here.
                    SELECT TOP (1)
                        @MpinId     = vendor_mpin_id,
                        @IsMpinSet  = CASE
                                          WHEN CONVERT(VARCHAR(100), DECRYPTBYPASSPHRASE(@PassPhrase, mpin)) = @MpinPlaceholder
                                          THEN 0 ELSE 1
                                      END
                    FROM NIV_Vendor_MPIN_Details WITH (UPDLOCK, HOLDLOCK)
                    WHERE vendorid = @VendorId
                    ORDER BY vendor_mpin_id DESC;
                    -------------------------------------------------------
                    -- 7c. OTP not verified yet: issue a new OTP
                    -------------------------------------------------------
                    IF @IsOtpVerified = 0
                    BEGIN
                        EXEC dbo.usp_generate_otp_guard
                             @vendor_id   = @VendorId,
                             @identifier  = @OtpIdentifier,
                             @otp_type    = @OtpType,
                             @ttl_seconds = @OtpTtlSec,
                             @otp         = @Otp OUTPUT;
                        -- ASSUMPTION: the guard returns a NULL OTP when it refuses to issue one
                        -- (e.g. too many attempts). Adjust if the guard signals this differently.
                        IF @Otp IS NULL
                        BEGIN
                            SET @StatusCode = @HttpTooManyRequests;
                            SET @ErrorCode  = 'OTP_RATE_LIMITED';
                            SET @Message    = 'Unable to generate OTP at this time. Please try again later.';
                        END
                    END
                    -------------------------------------------------------
                    -- 7d. Create or refresh the PENDING session
                    -------------------------------------------------------
                    IF @StatusCode IS NULL
                    BEGIN
                        IF @SessionStatus = 'P'
                        BEGIN
                            UPDATE NIV_Vendor_Sessions WITH (ROWLOCK)
                            SET refresh_token   = @EncryptedRefreshToken,
                                device_info     = @dinfo,
                                ipaddress       = @ipadd,
                                lastactivity_On = @Now,
                                expires_on      = @ExpiresOn
                            WHERE Vendorid = @VendorId
                              AND soc_id   = @SocietyId
                              AND isactive = 'P';
                            SET @SessionState = 'PENDING';
                        END
                        ELSE
                        BEGIN
                            INSERT INTO NIV_Vendor_Sessions WITH (ROWLOCK)
                                (Vendorid, soc_id, session_token, refresh_token, country_code,
                                 login_method, device_info, ipaddress,
                                 created_on, lastactivity_On, expires_on, isactive, revoked_on)
                            VALUES
                                (@VendorId, @SocietyId, @EncryptedSessionToken, @EncryptedRefreshToken, @contcode,
                                 'M', @dinfo, @ipadd,
                                 @Now, @Now, @ExpiresOn, 'P', CAST(0 AS DATETIME));   -- 1900-01-01 = "not revoked" sentinel (prefer NULL)
                            SET @SessionCreated = 1;
                            SET @SessionState   = 'CREATED';
                        END
                        -- Placeholder MPIN row, created once per vendor
                        IF @MpinId = 0
                        BEGIN
                            INSERT INTO NIV_Vendor_MPIN_Details WITH (ROWLOCK)
                                (vendorid, mpin, isactive, failed_attempts, locked_untill,
                                 created_on, updated_on, created_by, updated_by)
                            VALUES
                                (@VendorId, ENCRYPTBYPASSPHRASE(@PassPhrase, @MpinPlaceholder), 'P', 0, CAST(0 AS DATETIME),
                                 @Now, CAST(0 AS DATETIME), @VendorId, @VendorId);
                        END
                        ELSE
                        BEGIN
                            -- MPIN row already exists: touch the pending row only
                            -- (an already ACTIVE MPIN is left untouched by the isactive = 'P' filter)
                            UPDATE NIV_Vendor_MPIN_Details WITH (ROWLOCK)
                            SET isactive   = 'P',
                                updated_on = @Now,
                                updated_by = @VendorId
                            WHERE vendor_mpin_id = @MpinId
                              AND isactive       = 'P';
                        END
                        -- Decide the response for the client
                        IF @IsOtpVerified = 0
                        BEGIN
                            SET @StatusCode = CASE WHEN @SessionCreated = 1 THEN @HttpCreated ELSE @HttpAccepted END;
                            SET @Message    = 'OTP sent successfully.';
                            SET @NextStep   = 'VERIFY_OTP';
                        END
                        ELSE IF @IsMpinSet = 0
                        BEGIN
                            SET @StatusCode = @HttpMpinCreateRequired;
                            SET @Message    = 'OTP already verified. Please create your MPIN.';
                            SET @NextStep   = 'CREATE_MPIN';
                        END
                        ELSE
                        BEGIN
                            SET @StatusCode = @HttpMpinEntryRequired;
                            SET @Message    = 'Please enter your MPIN to continue.';
                            SET @NextStep   = 'ENTER_MPIN';
                        END
                    END
                END
                ---------------------------------------------------------------
                -- Single commit / rollback point
                -- FIX 31: OTP_RATE_LIMITED wrote nothing except the guard's own attempt
                -- counter, so it must be COMMITTED or the rate limit can never trip.
                ---------------------------------------------------------------
                IF @StatusCode >= 400 AND ISNULL(@ErrorCode, '') <> 'OTP_RATE_LIMITED'
                    ROLLBACK TRANSACTION;
                ELSE
                    COMMIT TRANSACTION;
            -- Build the payload after the transaction is closed.
            -- The OTP is delivered out-of-band (SMS / WhatsApp) and is ALSO echoed in data.otp
            -- whenever @ReturnOtpInResponse = 1 and an OTP was issued (testing only).
            IF @StatusCode BETWEEN 200 AND 299
            BEGIN
                SET @DataJson = (
                    SELECT
                        CASE WHEN @SessionCreated = 1 THEN @PlainSessionToken END   AS sessionToken,   -- INSERT only
                        CASE WHEN @SessionCreated = 0 THEN @PlainRefreshToken END   AS refreshToken,   -- UPDATE paths
                        @SessionState                                               AS sessionStatus,
                        @NextStep                                                   AS nextStep,
                        CAST(CASE WHEN @NextStep = 'VERIFY_OTP' THEN 1 ELSE 0 END AS BIT) AS otpRequired,
                        CASE WHEN @Otp IS NOT NULL THEN @OtpTtlSec END              AS otpExpiresInSeconds,
                        CONVERT(VARCHAR(33), @ExpiresOn, 126)                       AS sessionExpiresOn,
                        CASE WHEN @ReturnOtpInResponse = 1 THEN @Otp END            AS otp
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                );
            END
        END
    END TRY
    BEGIN CATCH
        -- Roll back any open transaction (XACT_ABORT may already have doomed it)
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        -- Do not leak internal error details to the client.
        -- TODO: log ERROR_NUMBER(), ERROR_MESSAGE(), ERROR_LINE(), ERROR_PROCEDURE()
        --       to an error log table here for support / diagnostics.
        SET @StatusCode = @HttpInternalError;
        SET @ErrorCode  = 'INTERNAL_SERVER_ERROR';
        SET @Message    = 'An unexpected error occurred. Please try again later.';
        SET @DataJson   = NULL;
    END CATCH
    ---------------------------------------------------------------------------
    -- 8. Single exit point: JSON response envelope
    ---------------------------------------------------------------------------
    SELECT
        CAST(CASE WHEN @StatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS success,
        @StatusCode                                                              AS statusCode,
        @ErrorCode                                                               AS errorCode,
        @Message                                                                 AS message,
        JSON_QUERY(@DataJson)                                                    AS data,
        CONVERT(VARCHAR(33), SYSUTCDATETIME(), 126) + 'Z'                        AS [timestamp]
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES;
END
GO
