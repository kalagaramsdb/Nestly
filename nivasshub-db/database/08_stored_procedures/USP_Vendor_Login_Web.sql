/****** Object:  StoredProcedure [dbo].[USP_Vendor_Login_Web]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 05-Nov-2026 - Venkata Ramana
-- Modified:    05-Nov-2026 - Venkata Ramana
-- Modified:    05-Nov-2026 - Venkata Ramana (Revision 2: parameter widths, role check, MPIN state)
-- Modified:    06-Nov-2026 - Venkata Ramana (Revision 3: web session scoping, MPIN success branch)
-- Modified:    06-Nov-2026 - Venkata Ramana (Revision 4: complete login when OTP verified + MPIN set)
-- Modified:    06-Nov-2026 - Venkata Ramana (Revision 5: unique error / success codes, token rule)
-- Modified:    23-Nov-2026 - Venkata Ramana (Revision 6: FCM device token validation, role rule, MPIN lock reset)
-- Modified:    02-Dec-2026 - Venkata Ramana (Revision 7: FCM token is the unique key, HTTP 500 on shared token fixed)
-- Description: Web login for Vendor / Staff (@usertype = 'S') and Admin (@usertype = 'A').
--
--              @usertype = 'S'  (Vendor / Staff, mobile + OTP + MPIN flow)
--                1. Validates input, country code, mobile number and IP address.
--                2. Validates vendor, society, contract, staff profile and KYC status.
--                3. Active web session            -> verifies MPIN, rotates refresh token, extends expiry (200).
--                4. OTP verified + MPIN created   -> verifies MPIN and completes the login in ONE call:
--                                                    pending session is activated, or an active one is created (200).
--                5. OTP not verified              -> issues OTP, creates / refreshes a PENDING session (201 / 202).
--                6. OTP verified, MPIN not created -> next step CREATE_MPIN (200).
--                Tokens: session created for the first time -> ONLY data.sessionToken is returned;
--                        session already existed            -> ONLY data.refreshToken is returned.
--                Only WEB sessions (login_method = 'W') are read, created or rotated here;
--                a vendor's mobile-app session is never touched by this procedure.
--                On a completed login the device FCM token is stored / refreshed in
--                NIV_FCM_Device_Token_Vendor. The FCM token is the UNIQUE KEY of that table
--                (unique index on fcm_token): if the token already exists - owned by this vendor
--                or by another vendor who used the same browser / device before - the row is
--                re-assigned to the vendor who is logging in now; otherwise a new row is inserted.
--
--              @usertype = 'A'  (Admin, mobile-or-email + password + society)
--                1. Validates input, mobile / email and IP address.
--                2. Validates society, user, password, verification flags and role.
--                3. Only the role configured in @AllowedAdminRoleId (currently 3) may log in
--                   through this procedure; every other role receives HTTP 403 ROLE_NOT_ALLOWED.
--                4. Creates / rotates the admin session, stamps last login, stores the device FCM
--                   token (NIV_FCM_Device_Token_Admin, same token-keyed rule as the vendor table),
--                   returns permissions.
--                5. Writes a LOGIN row to Niv_Admin_Audit_Logs (only on HTTP 200).
--
-- Parameters:  @vendormobile   - Mobile number (digits only) or, for admin, an e-mail address
--              @contcode       - Country calling code (not required for an admin e-mail login)
--              @vendormpin     - 4 digit MPIN            (mandatory when @usertype = 'S').
--                                Declared wider than 4 so over-long input is rejected by the
--                                validation instead of being silently truncated.
--              @usertype       - 'S' = Vendor / Staff, 'A' = Admin
--              @vendorpassword - Password                (mandatory when @usertype = 'A').
--                                Declared wide so long input is never silently truncated.
--              @society        - Society id              (mandatory when @usertype = 'A')
--              @ipadd          - Client IPv4 / IPv6 address
--              @dinfo          - Client device information / user agent
--              @fcm_token      - Firebase push token of the client device (mandatory)
--              @device_platform - 'WEB' | 'IOS' | 'ANDROID' (mandatory, case-insensitive)
--
-- Returns:     ONE row, ONE column [Result] holding a JSON envelope (same shape for every outcome):
--              {
--                "success"   : true | false,
--                "statusCode": 200,                      -- plain HTTP status code
--                "message"   : "Human readable text",
--                "successCode": null | "MACHINE_CODE",    -- unique per success outcome; null on error
--                "errorCode" : null | "MACHINE_CODE",    -- unique per error; null on success
--                "data"      : { ... } | null,           -- payload on success only
--                "traceId"   : "GUID",                   -- same GUID that is written to Niv_Error_Log on HTTP 500
--                "timestamp" : "2026-11-05T10:15:30.1234567Z"   -- UTC, ISO 8601
--              }
--
-- HTTP status codes used (plain, standard meanings):
--              200 OK                    login complete / next step returned
--              201 Created               new pending session created, OTP issued
--              202 Accepted              pending session reused, OTP re-issued
--              400 Bad Request           mandatory field missing / malformed (incl. invalid IP)
--              401 Unauthorized          wrong credentials (admin) / wrong MPIN (vendor)
--              403 Forbidden             society inactive, contract expired, profile / KYC pending,
--                                        action not allowed, role not allowed, MPIN locked,
--                                        unverified contact
--              404 Not Found             vendor not found
--              422 Unprocessable Entity  country code / mobile number is well-formed but not valid
--              429 Too Many Requests     OTP guard refused to issue an OTP
--              500 Internal Server Error unexpected database error (details only in Niv_Error_Log)
--
-- Code catalogue (every code below is used by exactly ONE outcome):
--   successCode                          HTTP  Meaning
--     OTP_SENT_SESSION_CREATED           201   OTP issued, new pending session (data.sessionToken)
--     OTP_SENT_SESSION_REUSED            202   OTP issued, pending session reused (data.refreshToken)
--     MPIN_CREATION_REQUIRED             200   OTP already verified, vendor must create an MPIN
--     LOGIN_SUCCESS_SESSION_CREATED      200   MPIN ok, new ACTIVE session created (data.sessionToken)
--     LOGIN_SUCCESS_SESSION_ACTIVATED    200   MPIN ok, pending session activated (data.refreshToken)
--     LOGIN_SUCCESS_SESSION_REFRESHED    200   MPIN ok, active session refreshed (data.refreshToken)
--     ADMIN_LOGIN_SUCCESS                200   admin login complete
--   errorCode                            HTTP
--     MOBILE_REQUIRED, USER_TYPE_REQUIRED, USER_TYPE_INVALID, COUNTRY_CODE_REQUIRED,
--     IP_REQUIRED, DEVICE_INFO_REQUIRED, FCM_TOKEN_REQUIRED, DEVICE_PLATFORM_REQUIRED,
--     DEVICE_PLATFORM_INVALID, MPIN_REQUIRED, MPIN_FORMAT_INVALID,
--     PASSWORD_REQUIRED, SOCIETY_REQUIRED, SOCIETY_INVALID, INVALID_IP_ADDRESS     400
--     INVALID_COUNTRY_CODE, INVALID_MOBILE_NUMBER                                  422
--     INVALID_MPIN, INVALID_CREDENTIALS                                            401
--     VENDOR_SOCIETY_INACTIVE, CONTRACT_EXPIRED, VENDOR_CONTRACT_NOT_ALLOWED,
--     STAFF_PROFILE_NOT_ALLOWED, PROFILE_PENDING, KYC_PENDING, MPIN_LOCKED,
--     ADMIN_SOCIETY_NOT_ALLOWED, ADMIN_SOCIETY_INACTIVE, MOBILE_NOT_VERIFIED,
--     EMAIL_NOT_VERIFIED, ROLE_NOT_ALLOWED                                         403
--     VENDOR_NOT_FOUND                                                             404
--     OTP_RATE_LIMITED                                                             429
--     INTERNAL_SERVER_ERROR                                                        500
--
-- Normalization notes (code level - this procedure cannot change table design):
--              * Single entry / single exit: every outcome sets @StatusCode, @ErrorCode, @Message,
--                @DataJson and the envelope is built ONCE at the bottom.
--              * Every literal (status codes, pass phrase, lock rules, society 1, allowed role)
--                is a named constant.
--              * Every fact is read once into a variable and reused (no repeated decrypt / lookup).
--              * Role / permission lookup relies on Niv_Role_Permissions (role -> permission), so no
--                permission data is duplicated in the procedure.
--              Schema level suggestions for BCNF review (not applied here):
--              * Niv_Vendor_Sessions.country_code duplicates Niv_Vendor.cont_code (depends on vendor,
--                not on the session key) - derive it by join instead of storing it.
--              * Niv_Vendor.contract_status is derivable from contract_end - store one, derive the other.
--              * Use NULL (not 1900-01-01 / 'N.A.' sentinels) for "never revoked / locked / no MPIN".
--              * Store a salted one-way hash for password and MPIN instead of reversible
--                ENCRYPTBYPASSPHRASE, and add a deterministic search hash column for phone / e-mail so
--                lookups do not have to decrypt every row (current lookups are table scans).
--
-- Production checklist (before deployment):
--              * Set @ReturnOtpInResponse = 0 (at 1 the OTP is echoed to the client - testing only).
--              * NIV_Guard_Otp_Verifications: a used OTP is treated as permanent proof of verification.
--                Add a validity window if the table has a created / used timestamp.
--              * Niv_Admin_Audit_Logs.ip_address is VARCHAR(45) (matches the 45 character IP check);
--                user_agent is a legacy TEXT column - keep @dinfo at 500 characters or less.
--              * NIV_Vendor_Sessions.login_method must hold 'W' for every existing web session row
--                (rows with NULL / another value would look like "no session" and force a new OTP).
--                Consider an index on (Vendorid, soc_id, login_method, isactive).
--              * NIV_FCM_Device_Token_Vendor / _Admin: check the column sizes against VARCHAR(900)
--                (fcm_token) and 500 (dinfo, ipadd); longer input would raise a truncation error (HTTP 500).
--              * NIV_FCM_Device_Token_Vendor / _Admin: there must be exactly ONE unique index, on
--                fcm_token alone (vendor table: IX_NIV_FCM_Device_Token_Vendor). Run
--                EXEC sp_helpindex on the admin table to confirm. Any other unique index (for example
--                on vendorid + device_platform) would bring the HTTP 500 back.
--              * fcm_token is case sensitive in FCM. Consider a binary collation
--                (Latin1_General_100_BIN2) on the column so tokens differing only by case are not
--                treated as the same token.
--              * Sessions are stamped login_method = 'W' even when @device_platform is IOS / ANDROID.
--                If mobile-app sessions use another login_method value, map it from @device_platform.
--
-- Change log:
--   Date         By               Description
--   -----------  ---------------  ------------------------------------------------------------------
--   05-Nov-2026  Venkata Ramana   Initial version.
--   05-Nov-2026  Venkata Ramana   Refactor:
--                                 * CREATE OR ALTER, SET NOCOUNT / XACT_ABORT ON, TRY...CATCH with
--                                   BEGIN / COMMIT / ROLLBACK TRANSACTION around all data changes.
--                                 * CATCH writes to Niv_Error_Log; client receives a generic 500 plus
--                                   traceId (raw ERROR_MESSAGE() is no longer leaked to the client).
--                                 * Admin login writes to Niv_Admin_Audit_Logs inside the transaction
--                                   (HTTP 200 only).
--                                 * Standard JSON envelope for ALL responses (previously vendor path
--                                   returned nothing and admin path used a different shape).
--                                 * Non-standard / misused codes (203, 208, 402, 409, 412, 423, 428)
--                                   replaced by plain HTTP codes; the business state is carried by
--                                   errorCode and data.nextStep instead.
--                                 * BUGS FIXED:
--                                   - Undeclared variables (@uname, @umail, @cont_code, @pwd, @soc_id,
--                                     @soc_status, @UserId, @AdminId, @RoleId, @SessionMins, @ErrorMsg,
--                                     @OldJson, @NewJson, @PermissionsJson, @IsMobileMatch ...).
--                                   - Leftover SSMS template line "SELECT <@Param1, sysname, @p1>..."
--                                     (syntax error).
--                                   - Admin path: error JSON was returned when @StatusCode IS NULL
--                                     (inverted) and then RETURNed, so a valid login never completed.
--                                   - @ErrorCode (VARCHAR) was assigned the number 401.
--                                   - @society (VARCHAR) compared with a BIGINT column; now validated
--                                     with TRY_CAST.
--                                   - Admin session update set revoked_at = GETDATE() on every login,
--                                     marking the freshly issued token as revoked; now reset to the
--                                     "not revoked" sentinel.
--                                   - @UserId (BIGINT) was overwritten with a VARCHAR display value;
--                                     dead / unused lookups (role name, society status) removed.
--                                   - Mobile validation was digits-only, which made the admin
--                                     "mobile or e-mail" login impossible; e-mail now accepted for admin.
--                                   - Admin errors disclosed whether a mobile / e-mail exists and was
--                                     verified BEFORE the password was checked (account enumeration);
--                                     password is now checked first and the failure is generic.
--                                   - IPv6 check accepted a leading / trailing single colon inside a
--                                     compressed address (e.g. ":1::2"); fixed.
--                                   - Vendor MPIN was mandatory but never verified; an ACTIVE session
--                                     was refreshed with only a mobile number (flagged SECURITY REVIEW
--                                     in the original). MPIN is now verified with a lockout
--                                     (5 failed attempts = 15 minutes) before tokens are rotated.
--                                   - OTP guard refusal rolled back the guard's own attempt counter;
--                                     that path now commits (nothing else has been written yet).
--                                   - @society was not trimmed / NULL-guarded; session minutes NULL
--                                     guard added (defaults to 30).
--                                 * Spelling corrected in messages and comments ("conuntry",
--                                   "Cahnge", "indetation" ...). Physical column name "locked_untill"
--                                   is kept as-is because it is the real column name.
--                                 * Consistent indentation; keywords upper-cased; dbo. schema prefix.
--   05-Nov-2026  Venkata Ramana   Revision 2:
--                                 * BUGS FIXED:
--                                   - @vendormpin VARCHAR(4) silently truncated input, so "12345"
--                                     became "1234" and passed the 4-digit check. Widened to
--                                     VARCHAR(50) so the validation sees the real input.
--                                   - @vendorpassword VARCHAR(100) silently truncated long passwords
--                                     (a truncated value could match a stored shorter password).
--                                     Widened to VARCHAR(500).
--                                   - Admin role check was a bare lowercase "else if @RoleId <> 3":
--                                     a NULL @RoleId let the check pass (NULL comparison is unknown),
--                                     the literal 3 was undocumented, and the message ended in "..".
--                                     Now uses the named constant @AllowedAdminRoleId, treats NULL
--                                     as not allowed (ISNULL) and has a clean message.
--                                   - @IsMpinSet was 1 whenever the decrypted MPIN was not the
--                                     placeholder, including when decryption returned NULL
--                                     (corrupt / wrong-key value). NULL is now treated as "MPIN not
--                                     set", so the client is sent to CREATE_MPIN.
--                                 * Header Description / Production checklist updated (role rule,
--                                   OTP echo, OTP validity window, audit column sizes).
--                                 * NOTE: the permissions query still has a role 1 (Super Admin)
--                                   branch. While only role 3 may log in, that branch is not
--                                   reachable; it is kept so the rule can be relaxed by changing
--                                   @AllowedAdminRoleId only.
--   06-Nov-2026  Venkata Ramana   Revision 3:
--                                 * Vendor session lookups, updates and the pending-session insert are
--                                   now scoped to login_method = 'W' (web), so a mobile-app session of
--                                   the same vendor is never read, rotated or extended by this procedure.
--                                 * BUGS FIXED:
--                                   - Successful-MPIN branch (7a) contained an IF EXISTS ... UPDATE ...
--                                     ELSE INSERT. The ELSE was unreachable (the active web session was
--                                     already located and locked by the UPDLOCK / HOLDLOCK read), and if
--                                     it had run it would have inserted a PENDING session after a correct
--                                     MPIN while still reporting REFRESHED. Removed; only the UPDATE
--                                     remains.
--                                   - The redundant IF EXISTS used WITH (NOLOCK) inside the transaction,
--                                     bypassing the locking already held. Removed with the check.
--                                   - Removed the no-op "login_method = 'W'" assignment from the active
--                                     session UPDATE (already guaranteed by the WHERE clause).
--                                 * Style: upper-cased keywords, consistent indentation and aligned
--                                   conditions in the edited blocks.
--                                 * Header Description and Production checklist updated (web-only
--                                   session rule, login_method data check, suggested index).
--   06-Nov-2026  Venkata Ramana   Revision 4:
--                                 * BUG FIXED: a vendor with a verified OTP and an existing MPIN but no
--                                   ACTIVE web session never got logged in. The MPIN sent with the
--                                   request was ignored, a PENDING session was created and the client
--                                   received 200 / nextStep ENTER_MPIN, asking for the MPIN again.
--                                   The MPIN is now verified (same lockout rules: 5 attempts = 15 min)
--                                   whenever there is an active web session OR (OTP verified AND MPIN
--                                   created). On success the pending web session is ACTIVATED (new
--                                   session + refresh token) or an ACTIVE one is created, and the
--                                   response is 200 'Login successful.' with nextStep NONE.
--                                 * OTP-verified check moved before the MPIN branch so one code path
--                                   serves every MPIN verification (no duplicated MPIN logic).
--                                 * nextStep ENTER_MPIN is no longer returned (it asked for data the
--                                   request already contained); the remaining steps are NONE,
--                                   VERIFY_OTP and CREATE_MPIN.
--                                 * New session state ACTIVATED (pending -> active). data.sessionToken
--                                   is returned whenever a new session token was stored, and
--                                   data.refreshToken on every completed login.
--                                 * New variable @SessionTokenIssued.   (removed again in Revision 5)
--   06-Nov-2026  Venkata Ramana   Revision 5:
--                                 * Every error now has its OWN errorCode and every success outcome its
--                                   OWN successCode (see the code catalogue in the header). Previously
--                                   VALIDATION_ERROR was shared by 11 different messages, ACTION_NOT_ALLOWED
--                                   by 2 vendor checks, and SOCIETY_INACTIVE by the vendor and admin paths.
--                                   Renamed: VALIDATION_ERROR -> MOBILE_REQUIRED, USER_TYPE_REQUIRED,
--                                   USER_TYPE_INVALID, COUNTRY_CODE_REQUIRED, IP_REQUIRED,
--                                   DEVICE_INFO_REQUIRED, MPIN_REQUIRED, MPIN_FORMAT_INVALID,
--                                   PASSWORD_REQUIRED, SOCIETY_REQUIRED, SOCIETY_INVALID;
--                                   ACTION_NOT_ALLOWED -> VENDOR_CONTRACT_NOT_ALLOWED,
--                                   STAFF_PROFILE_NOT_ALLOWED, ADMIN_SOCIETY_NOT_ALLOWED;
--                                   SOCIETY_INACTIVE -> VENDOR_SOCIETY_INACTIVE, ADMIN_SOCIETY_INACTIVE.
--                                   NOTE: clients that switch on these old codes must be updated.
--                                 * New envelope field successCode (null on error); errorCode stays
--                                   null on success.
--                                 * TOKEN RULE: a session created for the first time returns ONLY
--                                   data.sessionToken; any existing session (pending reuse, activation,
--                                   refresh) returns ONLY data.refreshToken. Activating a pending session
--                                   no longer replaces the session token issued at creation, so the
--                                   token the client already holds stays valid. @SessionTokenIssued
--                                   removed (it is now the same as @SessionCreated).
--   23-Nov-2026  Venkata Ramana   Revision 6:
--                                 * New request fields @fcm_token and @device_platform (WEB / IOS / ANDROID).
--                                   Device token is upserted into NIV_FCM_Device_Token_Vendor (vendor, on a
--                                   completed login only) and NIV_FCM_Device_Token_Admin (admin).
--                                 * BUGS FIXED:
--                                   - @fcm_token / @device_platform had no default and were never trimmed or
--                                     NULL-guarded. A NULL value passed "= ''" (NULL = '' is unknown), reached
--                                     the INSERT and ended as a generic HTTP 500. Now defaulted to NULL,
--                                     trimmed, and rejected with HTTP 400.
--                                   - The three new checks all used the shared errorCode VALIDATION_ERROR,
--                                     breaking the Revision 5 rule "one code per outcome". Replaced by
--                                     FCM_TOKEN_REQUIRED, DEVICE_PLATFORM_REQUIRED, DEVICE_PLATFORM_INVALID.
--                                   - @device_platform is upper-cased before the IN ('WEB','IOS','ANDROID')
--                                     check and before it is stored (stable value under any collation).
--                                   - Admin query hard-coded "role_id = 3" in the WHERE clause. A user with
--                                     another role was reported as INVALID_CREDENTIALS and ROLE_NOT_ALLOWED
--                                     became unreachable. Removed; @AllowedAdminRoleId is the only rule.
--                                   - Admin FCM block: existence check used NOLOCK (two parallel logins could
--                                     both INSERT); now UPDLOCK + HOLDLOCK. Variable @adminid casing fixed
--                                     (fails on a case-sensitive database), GETDATE() replaced by @Now,
--                                     keywords upper-cased.
--                                   - MPIN lock never reset: after the 15 minute lock expired the old
--                                     failed_attempts (5) stayed, so ONE wrong MPIN re-locked the vendor at
--                                     once. The counter is now treated as 0 once the lock has expired.
--                                 * Header: parameter list, code catalogue and production checklist updated.
--   02-Dec-2026  Venkata Ramana   Revision 7:
--                                 * BUG FIXED (HTTP 500 when a second user logs in with an FCM token that
--                                   is already stored): the FCM upsert looked for an existing row by
--                                   vendor + platform, but the unique index is on fcm_token alone
--                                   (IX_NIV_FCM_Device_Token_Vendor). User B logging in on the browser /
--                                   device that user A already used sent the SAME token, found no row of
--                                   his own, ran the INSERT and hit the unique index (error 2601 / 2627),
--                                   which the CATCH block turned into a generic HTTP 500. The same user
--                                   worked only because the UPDATE branch ran instead.
--                                 * The upsert (vendor and admin) is now keyed on the TOKEN:
--                                   UPDATE ... WHERE fcm_token = @fcm_token first (re-assigns the row to
--                                   the user who is logging in now, reactivates it, refreshes platform /
--                                   device info), and INSERT only when no row was updated.
--                                   An FCM token identifies a device / browser install, not a user, so the
--                                   token follows the last login on that device.
--                                 * updated_on is now set to @Now on INSERT instead of CAST(0 AS DATETIME)
--                                   (a 1900 date looked like "never updated" and made the row look stale).
--                                 * Other active tokens of the same user (other devices) are NOT
--                                   deactivated, so a login on a laptop does not silence the phone.
--                                 * Header: Description, production checklist and change log updated.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Vendor_Login_Web]
    @vendormobile    VARCHAR(20),
    @contcode        VARCHAR(10),
    @vendormpin      VARCHAR(50)  = NULL,      -- Wider than 4 on purpose: no silent truncation (validated as 4 digits below)
    @usertype        VARCHAR(10),
    @vendorpassword  VARCHAR(500) = NULL,      -- Wider than the column on purpose: no silent truncation
    @society         VARCHAR(50)  = NULL,
    @ipadd           VARCHAR(500),
    @dinfo           VARCHAR(500),
    @fcm_token       VARCHAR(900) = NULL,      -- NULL default: a missing value gives a clean HTTP 400, not a SQL error
    @device_platform VARCHAR(500) = NULL
AS
BEGIN
    -- NOCOUNT: stops "rows affected" messages interfering with the result set.
    -- XACT_ABORT: any run-time error dooms the transaction so CATCH can roll back cleanly.
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    ---------------------------------------------------------------------------
    -- 1. Declarations
    ---------------------------------------------------------------------------
    -- Response envelope
    DECLARE @TraceId    UNIQUEIDENTIFIER = NEWID();   -- Correlates the client response with Niv_Error_Log
    DECLARE @StatusCode INT              = NULL;      -- NULL = no outcome yet (keeps processing)
    DECLARE @ErrorCode  VARCHAR(50)      = NULL;      -- Machine readable error identifier (unique per error)
    DECLARE @SuccessCode VARCHAR(50)     = NULL;      -- Machine readable success identifier (unique per success outcome)
    DECLARE @Message    VARCHAR(500)     = NULL;      -- Human readable message
    DECLARE @DataJson   NVARCHAR(MAX)    = NULL;      -- Payload for successful responses
    DECLARE @Success    BIT              = 0;
    -- Plain HTTP status codes (change the numbers here only)
    DECLARE @HttpOk              INT = 200;
    DECLARE @HttpCreated         INT = 201;
    DECLARE @HttpAccepted        INT = 202;
    DECLARE @HttpBadRequest      INT = 400;
    DECLARE @HttpUnauthorized    INT = 401;
    DECLARE @HttpForbidden       INT = 403;
    DECLARE @HttpNotFound        INT = 404;
    DECLARE @HttpUnprocessable   INT = 422;
    DECLARE @HttpTooManyRequests INT = 429;
    DECLARE @HttpInternalError   INT = 500;
    -- Security / business constants
    -- NOTE: Hard-coded pass phrase kept for backward compatibility with existing encrypted data.
    --       Move to a certificate / symmetric key / Azure Key Vault when possible.
    DECLARE @PassPhrase          VARCHAR(100) = 'KTS';
    DECLARE @MpinPlaceholder     VARCHAR(10)  = 'N.A.';  -- Stored in mpin until the vendor creates a real MPIN
    DECLARE @ReturnOtpInResponse BIT          = 1;       -- 1 = echo OTP in data.otp. TESTING ONLY - set to 0 for production!
    DECLARE @PlatformSocietyId   BIGINT       = 1;       -- Society 1 is the platform society: admin login not allowed
    DECLARE @AllowedAdminRoleId  BIGINT       = 3;       -- Only this admin role may log in through this procedure
    DECLARE @MaxMpinAttempts     INT          = 5;       -- Failed MPIN attempts before lock
    DECLARE @MpinLockMinutes     INT          = 15;      -- Lock duration
    DECLARE @DefaultAdminMinutes INT          = 30;      -- Used when session_timeout_mins is NULL
    -- Time
    DECLARE @Now      DATETIME = GETDATE();              -- NOTE: prefer SYSUTCDATETIME() for new tables
    DECLARE @ZeroDate DATETIME = CONVERT(DATETIME, 0);   -- 1900-01-01 "never" sentinel used by existing tables
    -- Input normalisation / validation
    DECLARE @IsEmailLogin  BIT    = 0;
    DECLARE @SocietyIdIn   BIGINT = NULL;                -- @society converted to BIGINT
    DECLARE @MobileMinLen  INT;
    DECLARE @MobileMaxLen  INT;
    -- IP validation
    DECLARE @IsValidIP     BIT = 0;
    DECLARE @ColonCount    INT = 0;
    DECLARE @DblColonCount INT;
    DECLARE @V6Left        VARCHAR(500);
    DECLARE @V6Right       VARCHAR(500);
    DECLARE @V6Pos         INT;
    -- Vendor details
    DECLARE @VendorId       BIGINT      = 0;
    DECLARE @SocietyId      BIGINT      = 0;
    DECLARE @ContractStatus VARCHAR(10);
    DECLARE @ContractEnd    DATETIME;
    DECLARE @StaffStatus    VARCHAR(10) = NULL;          -- Niv_Staff_Details.status ('A' active, 'P' pending)
    -- MPIN details
    DECLARE @MpinId         BIGINT   = 0;
    DECLARE @IsMpinSet      BIT      = 0;
    DECLARE @IsMpinMatch    BIT      = 0;
    DECLARE @FailedAttempts INT      = 0;
    DECLARE @LockedUntil    DATETIME = NULL;             -- Physical column is spelled "locked_untill"
    -- Tokens
    DECLARE @PlainSessionToken     VARCHAR(500);
    DECLARE @PlainRefreshToken     VARCHAR(500);
    DECLARE @EncryptedSessionToken VARBINARY(MAX);
    DECLARE @EncryptedRefreshToken VARBINARY(MAX);
    -- Session / OTP
    DECLARE @SessionDays    INT          = 10;           -- Vendor session validity in days
    DECLARE @ExpiresOn      DATETIME     = NULL;
    DECLARE @SessionStatus  CHAR(1)      = NULL;         -- NULL = none, 'A' = active, 'P' = pending
    DECLARE @SessionCreated BIT          = 0;
    DECLARE @IsOtpVerified  BIT          = 0;
    DECLARE @Otp            VARCHAR(10)  = NULL;
    DECLARE @OtpTtlSec      INT          = 300;          -- OTP valid for 5 minutes
    DECLARE @OtpType        VARCHAR(50)  = 'GL';         -- OTP type: login
    DECLARE @OtpIdentifier  VARCHAR(500) = 'M';          -- Identifier type: mobile
    DECLARE @CommitOnError  BIT          = 0;            -- 1 = keep DML (e.g. failed MPIN counter) although status >= 400
    -- Response payload helpers
    DECLARE @SessionState VARCHAR(20) = NULL;            -- CREATED | PENDING | ACTIVATED | REFRESHED
    DECLARE @NextStep     VARCHAR(20) = NULL;            -- VERIFY_OTP | CREATE_MPIN | NONE
    -- Admin details
    DECLARE @UserId           BIGINT       = NULL;       -- Niv_Users.id
    DECLARE @AdminId          BIGINT       = NULL;       -- Niv_Admin_Users.admin_user_id
    DECLARE @RoleId           BIGINT       = NULL;
    DECLARE @SessionMins      INT          = NULL;
    DECLARE @IsMobileMatch    BIT          = 0;
    DECLARE @IsEmailMatch     BIT          = 0;
    DECLARE @IsMobileVerified BIT          = 0;
    DECLARE @IsEmailVerified  BIT          = 0;
    DECLARE @OldJson          NVARCHAR(MAX);
    DECLARE @NewJson          NVARCHAR(MAX);
    DECLARE @PermissionsJson  NVARCHAR(MAX);
    -- Error logging (filled in CATCH)
    DECLARE @ErrNumber  INT;
    DECLARE @ErrMessage NVARCHAR(4000);
    DECLARE @ErrLine    INT;
    DECLARE @ErrProc    NVARCHAR(400);
    BEGIN TRY
        ---------------------------------------------------------------------------
        -- 2. Normalise input (trim, NULL -> empty)
        ---------------------------------------------------------------------------
        SET @vendormobile    = LTRIM(RTRIM(ISNULL(@vendormobile,   '')));
        SET @contcode        = LTRIM(RTRIM(ISNULL(@contcode,       '')));
        SET @vendormpin      = LTRIM(RTRIM(ISNULL(@vendormpin,     '')));
        SET @usertype        = LTRIM(RTRIM(ISNULL(@usertype,       '')));
        SET @vendorpassword  = LTRIM(RTRIM(ISNULL(@vendorpassword, '')));
        SET @society         = LTRIM(RTRIM(ISNULL(@society,        '')));
        SET @ipadd           = LTRIM(RTRIM(ISNULL(@ipadd,          '')));
        SET @dinfo           = LTRIM(RTRIM(ISNULL(@dinfo,          '')));
        SET @fcm_token       = LTRIM(RTRIM(ISNULL(@fcm_token,      '')));
        SET @device_platform = UPPER(LTRIM(RTRIM(ISNULL(@device_platform, ''))));
        -- Admin may log in with an e-mail address instead of a mobile number
        IF @usertype = 'A' AND @vendormobile LIKE '%_@_%._%' AND @vendormobile NOT LIKE '% %'
            SET @IsEmailLogin = 1;
        ---------------------------------------------------------------------------
        -- 3. Mandatory field validation (HTTP 400)
        ---------------------------------------------------------------------------
        IF @vendormobile = ''
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'MOBILE_REQUIRED';
            SET @Message    = 'Enter mobile number.';
        END
        ELSE IF @usertype = ''
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'USER_TYPE_REQUIRED';
            SET @Message    = 'Select user type.';
        END
        ELSE IF @usertype NOT IN ('S', 'A')
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'USER_TYPE_INVALID';
            SET @Message    = 'Invalid user selection.';
        END
        ELSE IF @contcode = '' AND @IsEmailLogin = 0
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'COUNTRY_CODE_REQUIRED';
            SET @Message    = 'Enter country code.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'IP_REQUIRED';
            SET @Message    = 'Process declined. IP address is required.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'DEVICE_INFO_REQUIRED';
            SET @Message    = 'Process declined. Device information is required.';
        END
        ELSE IF @fcm_token = ''
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'FCM_TOKEN_REQUIRED';
            SET @Message    = 'Process declined. Device token is required.';
        END
        ELSE IF @device_platform = ''
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'DEVICE_PLATFORM_REQUIRED';
            SET @Message    = 'Process declined. Device platform is required.';
        END
        ELSE IF @device_platform NOT IN ('WEB', 'IOS', 'ANDROID')
        BEGIN
            SET @StatusCode = @HttpBadRequest;
            SET @ErrorCode  = 'DEVICE_PLATFORM_INVALID';
            SET @Message    = 'Invalid platform.';
        END
        -- User type specific mandatory fields
        IF @StatusCode IS NULL AND @usertype = 'S'
        BEGIN
            IF @vendormpin = ''
            BEGIN
                SET @StatusCode = @HttpBadRequest;
                SET @ErrorCode  = 'MPIN_REQUIRED';
                SET @Message    = 'Enter MPIN.';
            END
            ELSE IF @vendormpin LIKE '%[^0-9]%' OR LEN(@vendormpin) <> 4
            BEGIN
                SET @StatusCode = @HttpBadRequest;
                SET @ErrorCode  = 'MPIN_FORMAT_INVALID';
                SET @Message    = 'MPIN must be 4 digits.';
            END
        END
        ELSE IF @StatusCode IS NULL AND @usertype = 'A'
        BEGIN
            SET @SocietyIdIn = TRY_CAST(@society AS BIGINT);
            IF @vendorpassword = ''
            BEGIN
                SET @StatusCode = @HttpBadRequest;
                SET @ErrorCode  = 'PASSWORD_REQUIRED';
                SET @Message    = 'Enter password.';
            END
            ELSE IF @society = ''
            BEGIN
                SET @StatusCode = @HttpBadRequest;
                SET @ErrorCode  = 'SOCIETY_REQUIRED';
                SET @Message    = 'Select society.';
            END
            ELSE IF @SocietyIdIn IS NULL
            BEGIN
                SET @StatusCode = @HttpBadRequest;
                SET @ErrorCode  = 'SOCIETY_INVALID';
                SET @Message    = 'Invalid society.';
            END
        END
        ---------------------------------------------------------------------------
        -- 4. Country code / mobile number (or e-mail) validation (HTTP 422)
        ---------------------------------------------------------------------------
        IF @StatusCode IS NULL AND @IsEmailLogin = 0
        BEGIN
            SELECT
                @MobileMinLen = MobileMinLength,
                @MobileMaxLen = MobileMaxLength
            FROM Niv_Country_List WITH (NOLOCK)             -- Static master data: dirty read is acceptable
            WHERE country_calling_code = @contcode
              AND status = 'A';
            IF @MobileMinLen IS NULL OR @MobileMaxLen IS NULL
            BEGIN
                SET @StatusCode = @HttpUnprocessable;
                SET @ErrorCode  = 'INVALID_COUNTRY_CODE';
                SET @Message    = 'Please enter a valid country code.';
            END
            ELSE IF @vendormobile LIKE '%[^0-9]%'           -- digits only
                 OR LEN(@vendormobile) NOT BETWEEN @MobileMinLen AND @MobileMaxLen
            BEGIN
                SET @StatusCode = @HttpUnprocessable;
                SET @ErrorCode  = 'INVALID_MOBILE_NUMBER';
                SET @Message    = 'Please enter a valid mobile number.';
            END
        END
        ---------------------------------------------------------------------------
        -- 5. IP address validation, IPv4 / IPv6 (HTTP 400)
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
                            -- A half may not start / end with a stray single colon (e.g. ":1::2", "1::2:")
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
                SET @StatusCode = @HttpBadRequest;
                SET @ErrorCode  = 'INVALID_IP_ADDRESS';
                SET @Message    = 'Request declined. Invalid IP address.';
            END
        END
        ---------------------------------------------------------------------------
        -- 6. VENDOR / STAFF login (@usertype = 'S')
        ---------------------------------------------------------------------------
        IF @StatusCode IS NULL AND @usertype = 'S'
        BEGIN
            -----------------------------------------------------------------------
            -- 6a. Vendor, society and contract checks
            -- NOTE: decrypting v.phone for every row is a table scan; add a
            --       deterministic search hash column + index when volumes grow.
            -----------------------------------------------------------------------
            SELECT TOP (1)
                @VendorId       = v.vendor_id,
                @SocietyId      = v.society_id,
                @ContractEnd    = v.contract_end,
                @ContractStatus = v.contract_status
            FROM Niv_Vendor v WITH (NOLOCK)
            WHERE CONVERT(VARCHAR(50), DECRYPTBYPASSPHRASE(@PassPhrase, v.phone)) = @vendormobile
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
                SET @ErrorCode  = 'VENDOR_SOCIETY_INACTIVE';
                SET @Message    = 'Vendor society is not in active state.';
            END
            ELSE IF @ContractEnd IS NOT NULL AND @ContractEnd < @Now
            BEGIN
                SET @StatusCode = @HttpForbidden;
                SET @ErrorCode  = 'CONTRACT_EXPIRED';
                SET @Message    = 'Vendor contract has expired.';
            END
            ELSE IF @ContractStatus = 'N'
            BEGIN
                SET @StatusCode = @HttpForbidden;
                SET @ErrorCode  = 'VENDOR_CONTRACT_NOT_ALLOWED';
                SET @Message    = 'This action is not allowed for this vendor.';
            END
            -----------------------------------------------------------------------
            -- 6b. Staff profile status
            -----------------------------------------------------------------------
            IF @StatusCode IS NULL
            BEGIN
                SELECT TOP (1)
                    @StaffStatus = status
                FROM Niv_Staff_Details WITH (NOLOCK)
                WHERE vendor_id  = @VendorId
                  AND soc_id     = @SocietyId
                  AND staff_type = 'G'
                ORDER BY CASE WHEN status = 'A' THEN 0 ELSE 1 END;   -- an active row wins if several exist
                IF @StaffStatus IS NULL OR @StaffStatus NOT IN ('A', 'P')
                BEGIN
                    SET @StatusCode = @HttpForbidden;
                    SET @ErrorCode  = 'STAFF_PROFILE_NOT_ALLOWED';
                    SET @Message    = 'This action is not allowed for this vendor.';
                END
                ELSE IF @StaffStatus = 'P'
                BEGIN
                    SET @StatusCode = @HttpForbidden;
                    SET @ErrorCode  = 'PROFILE_PENDING';
                    SET @Message    = 'Your profile is pending approval. Please try again after it is activated.';
                END
            END
            -----------------------------------------------------------------------
            -- 6c. KYC status
            -----------------------------------------------------------------------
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
                SET @StatusCode = @HttpForbidden;
                SET @ErrorCode  = 'KYC_PENDING';
                SET @Message    = 'Your KYC is pending approval. Please try again after it is approved.';
            END
            -----------------------------------------------------------------------
            -- 6d. Session / OTP / MPIN handling (single transaction)
            -----------------------------------------------------------------------
            IF @StatusCode IS NULL
            BEGIN
                -- Tokens are generated only now, when @VendorId is known
                SET @PlainSessionToken     = CONCAT(@VendorId, '_session_', CONVERT(VARCHAR(64), CRYPT_GEN_RANDOM(32), 2));
                SET @PlainRefreshToken     = CONCAT(@VendorId, '_refresh_', CONVERT(VARCHAR(64), CRYPT_GEN_RANDOM(32), 2));
                SET @EncryptedSessionToken = ENCRYPTBYPASSPHRASE(@PassPhrase, @PlainSessionToken);
                SET @EncryptedRefreshToken = ENCRYPTBYPASSPHRASE(@PassPhrase, @PlainRefreshToken);
                SET @ExpiresOn             = DATEADD(DAY, @SessionDays, @Now);
                BEGIN TRANSACTION;
                    -- UPDLOCK + HOLDLOCK serialises concurrent logins of the same vendor,
                    -- preventing duplicate sessions. Active ('A') wins over pending ('P').
                    -- Only WEB sessions (login_method = 'W') are considered.
                    SELECT TOP (1)
                        @SessionStatus = isactive
                    FROM NIV_Vendor_Sessions WITH (UPDLOCK, HOLDLOCK)
                    WHERE Vendorid     = @VendorId
                      AND soc_id       = @SocietyId
                      AND login_method = 'W'
                      AND isactive IN ('A', 'P')
                    ORDER BY CASE WHEN isactive = 'A' THEN 0 ELSE 1 END,
                             created_on DESC;
                    -- Read the latest MPIN row once (state, match result, lock counters).
                    -- A NULL decrypt result (corrupt / wrong-key value) is treated as "MPIN not set"
                    -- and never as a match.
                    SELECT TOP (1)
                        @MpinId         = vendor_mpin_id,
                        @FailedAttempts = ISNULL(failed_attempts, 0),
                        @LockedUntil    = locked_untill,
                        @IsMpinSet      = CASE WHEN CONVERT(VARCHAR(100), DECRYPTBYPASSPHRASE(@PassPhrase, mpin)) IS NULL
                                                 OR CONVERT(VARCHAR(100), DECRYPTBYPASSPHRASE(@PassPhrase, mpin)) = @MpinPlaceholder
                                               THEN 0 ELSE 1 END,
                        @IsMpinMatch    = CASE WHEN CONVERT(VARCHAR(100), DECRYPTBYPASSPHRASE(@PassPhrase, mpin)) = @vendormpin
                                               THEN 1 ELSE 0 END
                    FROM NIV_Vendor_MPIN_Details WITH (UPDLOCK, HOLDLOCK)
                    WHERE vendorid = @VendorId
                    ORDER BY vendor_mpin_id DESC;
                    -------------------------------------------------------------------
                    -- 7a. Has the OTP already been verified? (only relevant without an active web session)
                    -- ASSUMPTION: a used OTP is permanent proof of verification. If the table has
                    -- a created / used timestamp, add a validity window to this check.
                    -------------------------------------------------------------------
                    IF ISNULL(@SessionStatus, '') <> 'A'
                       AND EXISTS (
                               SELECT 1
                               FROM NIV_Guard_Otp_Verifications
                               WHERE vendor_id  = @VendorId
                                 AND otp_type   = @OtpType
                                 AND identifier = @OtpIdentifier
                                 AND is_used    = 1
                           )
                        SET @IsOtpVerified = 1;
                    -------------------------------------------------------------------
                    -- 7b. MPIN login: an active web session, OR OTP verified + MPIN already created.
                    --     The MPIN sent with this request is verified here, so the client does not
                    --     have to be asked for it a second time.
                    -------------------------------------------------------------------
                    IF @SessionStatus = 'A' OR (@IsOtpVerified = 1 AND @IsMpinSet = 1)
                    BEGIN
                        -- A lock that has already expired (and was really set, not the 1900 sentinel)
                        -- must not keep the old failure count: start counting from zero again.
                        IF @LockedUntil IS NOT NULL
                           AND @LockedUntil > @ZeroDate
                           AND @LockedUntil <= @Now
                            SET @FailedAttempts = 0;
                        IF @LockedUntil IS NOT NULL AND @LockedUntil > @Now
                        BEGIN
                            SET @StatusCode = @HttpForbidden;
                            SET @ErrorCode  = 'MPIN_LOCKED';
                            SET @Message    = 'Too many failed attempts. Please try again later.';
                        END
                        ELSE IF @MpinId = 0 OR @IsMpinMatch = 0
                        BEGIN
                            -- Count the failure and lock when the limit is reached.
                            -- This update must survive although the response is an error.
                            IF @MpinId > 0
                            BEGIN
                                UPDATE NIV_Vendor_MPIN_Details WITH (ROWLOCK)
                                SET failed_attempts = @FailedAttempts + 1,
                                    locked_untill   = CASE WHEN @FailedAttempts + 1 >= @MaxMpinAttempts
                                                           THEN DATEADD(MINUTE, @MpinLockMinutes, @Now)
                                                           ELSE locked_untill END,
                                    updated_on      = @Now,
                                    updated_by      = @VendorId
                                WHERE vendor_mpin_id = @MpinId;
                                SET @CommitOnError = 1;
                            END
                            SET @StatusCode = @HttpUnauthorized;
                            SET @ErrorCode  = 'INVALID_MPIN';
                            SET @Message    = 'Invalid MPIN.';
                        END
                        ELSE
                        BEGIN
                            -- Correct MPIN: leave the web session ACTIVE with fresh tokens
                            IF @SessionStatus = 'A'
                            BEGIN
                                -- Active web session: rotate the refresh token and extend expiry
                                UPDATE NIV_Vendor_Sessions WITH (ROWLOCK)
                                SET refresh_token   = @EncryptedRefreshToken,
                                    device_info     = @dinfo,
                                    ipaddress       = @ipadd,
                                    lastactivity_On = @Now,
                                    expires_on      = @ExpiresOn
                                WHERE Vendorid     = @VendorId
                                  AND soc_id       = @SocietyId
                                  AND login_method = 'W'
                                  AND isactive     = 'A';
                                SET @SessionState = 'REFRESHED';
                            END
                            ELSE IF @SessionStatus = 'P'
                            BEGIN
                                -- Pending web session: activate it and rotate the refresh token
                                -- (the session token issued when the session was created is kept)
                                UPDATE NIV_Vendor_Sessions WITH (ROWLOCK)
                                SET refresh_token   = @EncryptedRefreshToken,
                                    device_info     = @dinfo,
                                    ipaddress       = @ipadd,
                                    lastactivity_On = @Now,
                                    expires_on      = @ExpiresOn,
                                    isactive        = 'A'
                                WHERE Vendorid     = @VendorId
                                  AND soc_id       = @SocietyId
                                  AND login_method = 'W'
                                  AND isactive     = 'P';
                                SET @SessionState = 'ACTIVATED';
                            END
                            ELSE
                            BEGIN
                                -- No web session at all: create an ACTIVE one
                                INSERT INTO NIV_Vendor_Sessions WITH (ROWLOCK)
                                    (Vendorid, soc_id, session_token, refresh_token, country_code,
                                     login_method, device_info, ipaddress,
                                     created_on, lastactivity_On, expires_on, isactive, revoked_on)
                                VALUES
                                    (@VendorId, @SocietyId, @EncryptedSessionToken, @EncryptedRefreshToken, @contcode,
                                     'W', @dinfo, @ipadd,
                                     @Now, @Now, @ExpiresOn, 'A', @ZeroDate);   -- 1900-01-01 = "not revoked" sentinel (prefer NULL)
                                SET @SessionCreated = 1;
                                SET @SessionState   = 'CREATED';
                            END
                            -- Successful MPIN: reset the failure counter
                            UPDATE NIV_Vendor_MPIN_Details WITH (ROWLOCK)
                            SET failed_attempts = 0,
                                locked_untill   = @ZeroDate,
                                updated_on      = @Now,
                                updated_by      = @VendorId
                            WHERE vendor_mpin_id = @MpinId;
                            -- Device push token. The FCM token identifies a device / browser install,
                            -- NOT a user, and the table has a UNIQUE index on fcm_token. So the upsert is
                            -- keyed on the TOKEN: if it already exists (this vendor, or another vendor who
                            -- used the same device before) the row is re-assigned to the vendor logging in
                            -- now; INSERT runs only for a brand-new token. Other tokens of this vendor
                            -- (other devices) are left untouched.
                            -- UPDLOCK + HOLDLOCK: two parallel logins with the same token cannot both INSERT.
                            UPDATE NIV_FCM_Device_Token_Vendor WITH (UPDLOCK, HOLDLOCK)
                            SET vendorid        = @VendorId,
                                device_platform = @device_platform,
                                dinfo           = @dinfo,
                                ipadd           = @ipadd,
                                isactive        = 'A',
                                updated_on      = @Now
                            WHERE fcm_token = @fcm_token;
                            -- Re-check the table instead of trusting @@ROWCOUNT (a trigger can change it)
                            IF NOT EXISTS (SELECT 1 FROM NIV_FCM_Device_Token_Vendor WITH (UPDLOCK, HOLDLOCK)
                                           WHERE fcm_token = @fcm_token)
                            BEGIN
                                INSERT INTO NIV_FCM_Device_Token_Vendor WITH (ROWLOCK)
                                    (vendorid, fcm_token, device_platform, dinfo, ipadd, isactive, created_on, updated_on)
                                VALUES
                                    (@VendorId, @fcm_token, @device_platform, @dinfo, @ipadd, 'A', @Now, @Now);
                            END
                            SET @StatusCode  = @HttpOk;
                            SET @Message     = 'Login successful.';
                            SET @NextStep    = 'NONE';
                            SET @SuccessCode = CASE @SessionState
                                                   WHEN 'REFRESHED' THEN 'LOGIN_SUCCESS_SESSION_REFRESHED'
                                                   WHEN 'ACTIVATED' THEN 'LOGIN_SUCCESS_SESSION_ACTIVATED'
                                                   ELSE                  'LOGIN_SUCCESS_SESSION_CREATED'
                                               END;
                        END
                    END
                    ELSE
                    BEGIN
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
                                SET @StatusCode    = @HttpTooManyRequests;
                                SET @ErrorCode     = 'OTP_RATE_LIMITED';
                                SET @Message       = 'Unable to generate OTP at this time. Please try again later.';
                                SET @CommitOnError = 1;   -- nothing else written yet; keep the guard's own attempt counter
                            END
                        END
                        -------------------------------------------------------
                        -- 7d. Create or refresh the PENDING session, then decide the next step
                        --     (reached only when the OTP is not verified, or the MPIN is not created yet)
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
                                WHERE Vendorid     = @VendorId
                                  AND soc_id       = @SocietyId
                                  AND login_method = 'W'
                                  AND isactive     = 'P';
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
                                     'W', @dinfo, @ipadd,
                                     @Now, @Now, @ExpiresOn, 'P', @ZeroDate);   -- 1900-01-01 = "not revoked" sentinel (prefer NULL)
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
                                    (@VendorId, ENCRYPTBYPASSPHRASE(@PassPhrase, @MpinPlaceholder), 'P', 0, @ZeroDate,
                                     @Now, @ZeroDate, @VendorId, @VendorId);
                            END
                            ELSE
                            BEGIN
                                -- MPIN row already exists: touch the pending row only
                                -- (an already ACTIVE MPIN is left untouched by the isactive = 'P' filter)
                                UPDATE NIV_Vendor_MPIN_Details WITH (ROWLOCK)
                                SET updated_on = @Now,
                                    updated_by = @VendorId
                                WHERE vendor_mpin_id = @MpinId
                                  AND isactive       = 'P';
                            END
                            -- Decide the response for the client (business state is in data.nextStep)
                            IF @IsOtpVerified = 0
                            BEGIN
                                SET @StatusCode  = CASE WHEN @SessionCreated = 1 THEN @HttpCreated ELSE @HttpAccepted END;
                                SET @Message     = 'OTP sent successfully.';
                                SET @NextStep    = 'VERIFY_OTP';
                                SET @SuccessCode = CASE WHEN @SessionCreated = 1 THEN 'OTP_SENT_SESSION_CREATED' ELSE 'OTP_SENT_SESSION_REUSED' END;
                            END
                            ELSE
                            BEGIN
                                -- OTP verified but no real MPIN yet
                                SET @StatusCode  = @HttpOk;
                                SET @Message     = 'OTP already verified. Please create your MPIN.';
                                SET @NextStep    = 'CREATE_MPIN';
                                SET @SuccessCode = 'MPIN_CREATION_REQUIRED';
                            END
                        END
                    END
                    -------------------------------------------------------------------
                    -- Single commit / rollback point for the vendor path
                    -------------------------------------------------------------------
                    IF @StatusCode BETWEEN 200 AND 299 OR @CommitOnError = 1
                        COMMIT TRANSACTION;
                    ELSE
                        ROLLBACK TRANSACTION;
                -- Build the payload after the transaction is closed.
                -- TOKEN RULE: session created for the first time -> ONLY data.sessionToken;
                --             session already existed            -> ONLY data.refreshToken.
                -- The OTP is delivered out-of-band (SMS / WhatsApp) and is ALSO echoed in data.otp
                -- whenever @ReturnOtpInResponse = 1 and an OTP was issued (testing only).
                IF @StatusCode BETWEEN 200 AND 299
                BEGIN
                    SET @DataJson = (
                        SELECT
                            CASE WHEN @SessionCreated = 1 THEN @PlainSessionToken END         AS sessionToken,   -- session created for the first time: session token ONLY
                            CASE WHEN @SessionCreated = 0 THEN @PlainRefreshToken END         AS refreshToken,   -- existing session (pending / activated / refreshed): refresh token ONLY
                            @SessionState                                                     AS sessionStatus,
                            @NextStep                                                         AS nextStep,
                            CAST(CASE WHEN @NextStep = 'VERIFY_OTP' THEN 1 ELSE 0 END AS BIT) AS otpRequired,
                            CASE WHEN @Otp IS NOT NULL THEN @OtpTtlSec END                    AS otpExpiresInSeconds,
                            CONVERT(VARCHAR(33), @ExpiresOn, 126)                             AS sessionExpiresOn,
                            CASE WHEN @ReturnOtpInResponse = 1 THEN @Otp END                  AS otp
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                    );
                END
            END
        END
        ---------------------------------------------------------------------------
        -- 8. ADMIN login (@usertype = 'A')
        ---------------------------------------------------------------------------
        IF @StatusCode IS NULL AND @usertype = 'A'
        BEGIN
            -----------------------------------------------------------------------
            -- 8a. Society checks
            -----------------------------------------------------------------------
            IF @SocietyIdIn = @PlatformSocietyId
            BEGIN
                SET @StatusCode = @HttpForbidden;
                SET @ErrorCode  = 'ADMIN_SOCIETY_NOT_ALLOWED';
                SET @Message    = 'Action not allowed for this user.';
            END
            ELSE IF NOT EXISTS (
                        SELECT 1
                        FROM Niv_Society_Registrations WITH (NOLOCK)
                        WHERE soc_id   = @SocietyIdIn
                          AND isactive = 'A'
                    )
            BEGIN
                SET @StatusCode = @HttpForbidden;
                SET @ErrorCode  = 'ADMIN_SOCIETY_INACTIVE';
                SET @Message    = 'Invalid society or society is inactive.';
            END
            -----------------------------------------------------------------------
            -- 8b. Locate the user by mobile (+ country code) or e-mail
            -- NOTE: decrypting every row of the society is a scan; consider a search hash column.
            -----------------------------------------------------------------------
            IF @StatusCode IS NULL
            BEGIN
                SELECT TOP (1)
                    @UserId           = id,
                    @IsMobileMatch    = CASE WHEN @IsEmailLogin = 0 THEN 1 ELSE 0 END,
                    @IsEmailMatch     = @IsEmailLogin,
                    @IsMobileVerified = CASE WHEN mobile_verified = 'Y' THEN 1 ELSE 0 END,
                    @IsEmailVerified  = CASE WHEN email_verified  = 'Y' THEN 1 ELSE 0 END
                FROM Niv_Users WITH (NOLOCK)
                WHERE soc_id   = @SocietyIdIn
                  AND isactive = 'A'
                  AND (
                        (@IsEmailLogin = 0
                         AND mobile_Country_Code = @contcode
                         AND CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, mobile_number)) = @vendormobile)
                     OR (@IsEmailLogin = 1
                         AND CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, email)) = @vendormobile)
                      )
                ORDER BY id;
            END
            -----------------------------------------------------------------------
            -- 8c. Verify the password (case sensitive), read the admin profile and
            --     check verification flags and role.
            --     Unknown user and wrong password give the SAME response so that
            --     the API cannot be used to discover which accounts exist.
            -----------------------------------------------------------------------
            IF @StatusCode IS NULL
            BEGIN
                IF @UserId IS NOT NULL
                BEGIN
                    SELECT TOP (1)
                        @AdminId     = admin_user_id,
                        @SessionMins = ISNULL(session_timeout_mins, @DefaultAdminMinutes),
                        @RoleId      = role_id
                    FROM Niv_Admin_Users WITH (NOLOCK)
                    WHERE user_id   = @UserId
                      AND is_active = 'A'
                      AND CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, Password_hash))
                              COLLATE Latin1_General_100_CS_AS = @vendorpassword
                    ORDER BY admin_user_id;
                END
                IF @AdminId IS NULL
                BEGIN
                    SET @StatusCode = @HttpUnauthorized;
                    SET @ErrorCode  = 'INVALID_CREDENTIALS';
                    SET @Message    = 'Login failed.';
                END
                ELSE IF @IsMobileMatch = 1 AND @IsMobileVerified = 0
                BEGIN
                    SET @StatusCode = @HttpForbidden;
                    SET @ErrorCode  = 'MOBILE_NOT_VERIFIED';
                    SET @Message    = 'Mobile not verified.';
                END
                ELSE IF @IsEmailMatch = 1 AND @IsEmailVerified = 0
                BEGIN
                    SET @StatusCode = @HttpForbidden;
                    SET @ErrorCode  = 'EMAIL_NOT_VERIFIED';
                    SET @Message    = 'Email not verified.';
                END
                -- Only the configured role may log in; a NULL role is treated as not allowed
                ELSE IF ISNULL(@RoleId, 0) <> @AllowedAdminRoleId
                BEGIN
                    SET @StatusCode = @HttpForbidden;
                    SET @ErrorCode  = 'ROLE_NOT_ALLOWED';
                    SET @Message    = 'Action not allowed.';
                END
            END
            -----------------------------------------------------------------------
            -- 8d. Create / rotate the session, stamp last login, audit (one transaction)
            -----------------------------------------------------------------------
            IF @StatusCode IS NULL
            BEGIN
                BEGIN TRANSACTION;
                    SET @ExpiresOn = DATEADD(MINUTE, @SessionMins, @Now);
                    -- AUDIT: capture the OLD state BEFORE the session is changed.
                    -- Holds the previous last_login_at and previous session ip / device / expiry
                    -- (all NULL on a first-ever login). No password or token is ever included.
                    SET @OldJson = (
                        SELECT u.last_login_at,
                               s.ip_address,
                               s.device_info,
                               s.expires_at
                        FROM Niv_Admin_Users u WITH (NOLOCK)
                        LEFT JOIN Niv_Admin_Sessions s WITH (NOLOCK)
                               ON s.admin_user_id = u.admin_user_id
                        WHERE u.admin_user_id = @AdminId
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                    );
                    -- Cryptographically strong refresh token
                    SET @PlainRefreshToken     = CONCAT(@AdminId, '_refresh_', CONVERT(VARCHAR(64), CRYPT_GEN_RANDOM(32), 2));
                    SET @EncryptedRefreshToken = ENCRYPTBYPASSPHRASE(@PassPhrase, @PlainRefreshToken);
                    -- UPDLOCK + HOLDLOCK: two simultaneous logins of one admin cannot both INSERT
                    IF NOT EXISTS (
                           SELECT 1
                           FROM Niv_Admin_Sessions WITH (UPDLOCK, HOLDLOCK)
                           WHERE admin_user_id = @AdminId
                       )
                    BEGIN
                        -- No session row yet: create one.
                        -- revoked_at uses the zero-date sentinel (1900-01-01) = "not revoked".
                        INSERT INTO Niv_Admin_Sessions WITH (ROWLOCK)
                            (admin_user_id, session_token, device_info, ip_address,
                             started_at, expires_at, revoked_at, soc_id)
                        VALUES
                            (@AdminId, @EncryptedRefreshToken, @dinfo, @ipadd,
                             @Now, @ExpiresOn, @ZeroDate, @SocietyIdIn);
                    END
                    ELSE
                    BEGIN
                        -- Existing session row: rotate the token and refresh its lifetime.
                        -- started_at is intentionally left unchanged on refresh.
                        -- revoked_at is reset because the row now holds a brand-new, valid token.
                        UPDATE Niv_Admin_Sessions WITH (ROWLOCK)
                        SET session_token = @EncryptedRefreshToken,
                            ip_address    = @ipadd,
                            device_info   = @dinfo,
                            soc_id        = @SocietyIdIn,
                            expires_at    = @ExpiresOn,
                            revoked_at    = @ZeroDate
                        WHERE admin_user_id = @AdminId;
                    END
                    -- Device push token. Same rule as the vendor path: the FCM token identifies a
                    -- device / browser install and is the UNIQUE key of the table, so the upsert is
                    -- keyed on the TOKEN. An existing row (this admin, or another admin who used the
                    -- same device before) is re-assigned to the admin logging in now; INSERT runs only
                    -- for a brand-new token. Other tokens of this admin are left untouched.
                    -- UPDLOCK + HOLDLOCK: two simultaneous logins with the same token cannot both INSERT.
                    UPDATE NIV_FCM_Device_Token_Admin WITH (UPDLOCK, HOLDLOCK)
                    SET adminid         = @AdminId,
                        device_platform = @device_platform,
                        dinfo           = @dinfo,
                        ipadd           = @ipadd,
                        isactive        = 'A',
                        updated_on      = @Now
                    WHERE fcm_token = @fcm_token;
                    -- Re-check the table instead of trusting @@ROWCOUNT (a trigger can change it)
                    IF NOT EXISTS (SELECT 1 FROM NIV_FCM_Device_Token_Admin WITH (UPDLOCK, HOLDLOCK)
                                   WHERE fcm_token = @fcm_token)
                    BEGIN
                        INSERT INTO NIV_FCM_Device_Token_Admin WITH (ROWLOCK)
                            (adminid, fcm_token, device_platform, dinfo, ipadd, isactive, created_on, updated_on)
                        VALUES
                            (@AdminId, @fcm_token, @device_platform, @dinfo, @ipadd, 'A', @Now, @Now);
                    END
                    -- Track last login time
                    UPDATE Niv_Admin_Users WITH (ROWLOCK)
                    SET last_login_at = @Now
                    WHERE admin_user_id = @AdminId
                      AND is_active     = 'A';
                    -- Permissions: role 1 (Super Admin) gets every permission,
                    -- every other role only those mapped in Niv_Role_Permissions.
                    SET @PermissionsJson = (
                        SELECT p.module_group,
                               p.module_name,
                               p.action
                        FROM dbo.Niv_Permissions p WITH (NOLOCK)
                        WHERE @RoleId = 1
                           OR EXISTS (SELECT 1
                                      FROM dbo.Niv_Role_Permissions rp WITH (NOLOCK)
                                      WHERE rp.role_id       = @RoleId
                                        AND rp.permission_id = p.permission_id)
                        ORDER BY p.module_group, p.module_name, p.action
                        FOR JSON PATH
                    );
                    SET @PermissionsJson = ISNULL(@PermissionsJson, '[]');   -- never return null
                    -- AUDIT: capture the NEW state and write the audit row INSIDE the transaction,
                    -- so the audit entry and the session change succeed or fail together.
                    SET @NewJson = (
                        SELECT u.last_login_at,
                               u.role_id,
                               s.ip_address,
                               s.device_info,
                               s.expires_at
                        FROM Niv_Admin_Users u
                        JOIN Niv_Admin_Sessions s
                               ON s.admin_user_id = u.admin_user_id
                        WHERE u.admin_user_id = @AdminId
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                    );
                    INSERT INTO dbo.Niv_Admin_Audit_Logs WITH (ROWLOCK)
                        (admin_user_id, society_id, action, module_name, entity_type, entity_id,
                         old_value_json, new_value_json, ip_address, user_agent, created_at)
                    VALUES
                        (@AdminId, @SocietyIdIn, 'LOGIN', 'LOGIN', 'ADMIN', @AdminId,
                         @OldJson, @NewJson, @ipadd, @dinfo, @Now);
                COMMIT TRANSACTION;
                SET @StatusCode  = @HttpOk;
                SET @Message     = 'Login successful.';
                SET @SuccessCode = 'ADMIN_LOGIN_SUCCESS';
                SET @DataJson = (
                    SELECT
                        @PlainRefreshToken                    AS refreshToken,
                        CONVERT(VARCHAR(33), @ExpiresOn, 126) AS sessionExpiresOn,
                        JSON_QUERY(@PermissionsJson)          AS permissions    -- keeps it a real array, not an escaped string
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                );
            END
        END
    END TRY
    BEGIN CATCH
        -- Capture the error details FIRST (any statement below would reset them)
        SELECT @ErrNumber  = ERROR_NUMBER(),
               @ErrMessage = ERROR_MESSAGE(),
               @ErrLine    = ERROR_LINE(),
               @ErrProc    = ISNULL(ERROR_PROCEDURE(), OBJECT_NAME(@@PROCID));
        -- Undo every partial change, THEN log (so the log row is not rolled back)
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        -- Logging must never mask the original error: swallow any failure here
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES
                (@TraceId, @ErrProc, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Intentionally empty
        END CATCH
        -- Generic message to the client; the details are in Niv_Error_Log under traceId
        SET @StatusCode  = @HttpInternalError;
        SET @ErrorCode   = 'INTERNAL_SERVER_ERROR';
        SET @Message     = 'An unexpected error occurred. Please contact support with the trace id.';
        SET @DataJson    = NULL;
        SET @SuccessCode = NULL;
    END CATCH
    ---------------------------------------------------------------------------
    -- 9. Single exit: standard JSON response envelope
    ---------------------------------------------------------------------------
    SET @Success = CASE WHEN @StatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END;
    SELECT (
        SELECT
            @Success                                                          AS success,
            @StatusCode                                                       AS statusCode,
            @Message                                                          AS message,
            @SuccessCode                                                      AS successCode,
            @ErrorCode                                                        AS errorCode,
            JSON_QUERY(@DataJson)                                             AS data,
            CONVERT(VARCHAR(36), @TraceId)                                    AS traceId,
            CONVERT(VARCHAR(33), SYSUTCDATETIME(), 126) + 'Z'                 AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    ) AS Result;
END
GO
