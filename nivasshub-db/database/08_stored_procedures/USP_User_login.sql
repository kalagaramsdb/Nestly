/****** Object:  StoredProcedure [dbo].[USP_User_login]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================================================
-- Procedure:   USP_User_login
-- Author:      Venkata Ramana
-- Create date: 2026-09-03
-- Modified By: Himasaiteja (2026-08-26), Venkata Ramana (2026-09-03),
--              Venkata Ramana (review pass, 2026-10-26)
-- Modified date: 2026-10-26
-- Description: Authenticates a member (via email OR mobile number + country
--              code) and password, validates that the user, the society the
--              user belongs to, and the society's subscription are all in
--              good standing, then creates (or refreshes) a session record
--              and returns a refresh token to the caller.
--
-- Parameters:
--   @umail      Email address OR mobile number of the user logging in.
--   @pwd        Plain-text password supplied by the caller.
--   @cont_code  Country calling code (required only when @umail is a
--               mobile number, e.g. '91').
--   @ipadd      IPv4 or IPv6 address the login request originated from.
--   @dinfo      Free-text device information (device id / model / OS etc).
--
-- Returns:     A single JSON object, in a standard REST-style envelope:
--                {
--                  "success":    <bool>,             -- true only on 200
--                  "statusCode": <int>,               -- HTTP-style status code
--                  "message":    <string>,            -- Human readable message
--                  "data": {
--                      "refreshToken": <string|null>  -- present only on success
--                  }
--                }
--
-- HTTP-style status codes used:
--   200  OK                   - Login successful.
--   400  Bad Request          - Missing/malformed input (email, mobile,
--                                country code, password, ip, device info).
--   401  Unauthorized         - Credentials did not match any active user.
--   402  Payment Required     - Society subscription has expired.
--   403  Forbidden            - User/society exists but is inactive, not
--                                verified, has no login access, or the
--                                subscription plan itself is inactive.
--   500  Internal Server Error- Unhandled exception; transaction rolled back.
--
-- =============================================================================
-- Change Log
-- -----------------------------------------------------------------------------
-- Date         Author            Description
-- -----------  ----------------  -------------------------------------------
-- 2026-08-26   Himasaiteja       Full review/rewrite. Bugs fixed:
--                                 1. Subscription-expiry check was INVERTED:
--                                    it looked for a row where end_date is
--                                    ALREADY in the past and raised
--                                    "expired" only when such a row did NOT
--                                    exist. Corrected to look for an ACTIVE
--                                    subscription whose end_date has NOT
--                                    yet passed; "expired" is now raised
--                                    when that row is missing.
--                                    [NOTE 2026-10-26: this corrected check
--                                    is currently commented out - see
--                                    item 16.]
--                                 2. Email/mobile verification check was
--                                    INVERTED: original required
--                                    email_verified = 'Y' AND
--                                    mobile_verified = 'N' to succeed
--                                    (i.e. mobile HAD to be unverified).
--                                    Corrected to require at least one of
--                                    email_verified/mobile_verified = 'Y'.
--                                 3. "@uid IS NULL AND @uid = 0" can never
--                                    be true (@uid is initialized to 0, not
--                                    NULL, and SELECT ... INTO leaves it at
--                                    0 when no row matches). Corrected to a
--                                    simple @uid = 0 check, and moved to the
--                                    FIRST check in the chain so we never
--                                    dereference @user_status /
--                                    @email_verified while they are still
--                                    NULL (which previously caused every
--                                    comparison against them to evaluate to
--                                    UNKNOWN and silently fall through).
--                                 4. Every downstream validation step is now
--                                    guarded with "IF @ErrorCode IS NULL" so
--                                    processing stops at the first failure
--                                    instead of continuing to run
--                                    (and potentially overwrite) state after
--                                    an error has already been raised.
--                                 5. The stray "SELECT billing_cycle FROM
--                                    ..." statement was not assigned to a
--                                    variable, which meant it was returned
--                                    to the caller as an unintended, extra
--                                    result set. Now assigned to @bcycle.
--                                 6. @country_code was only ever populated
--                                    inside the INSERT (new session) branch.
--                                    The UPDATE (refresh session) branch
--                                    referenced @country_code in its WHERE
--                                    clause while it was still NULL, so the
--                                    UPDATE would match zero rows. Moved the
--                                    @country_code resolution above the
--                                    branch so both paths have it.
--                                 7. The UPDATE branch was setting
--                                    "revoked_on = GETDATE()" on a session
--                                    it was simultaneously keeping
--                                    isactive = 'A' for - i.e. it revoked
--                                    the session it had just refreshed.
--                                    Removed; revoked_on should only be
--                                    stamped when a session is actually
--                                    revoked.
--                                 8. All validation/lookup queries now
--                                    consistently scope by @soc_id where
--                                    applicable.
--                                 9. Wrapped the data-modifying section
--                                    (session insert/update) in
--                                    BEGIN TRY/CATCH + BEGIN TRAN/COMMIT/
--                                    ROLLBACK so a failure can't leave a
--                                    half-written session row.
--                                10. Replaced the flat 400-for-everything
--                                    status scheme with proper HTTP-style
--                                    codes (see header above).
--                                11. Response is now emitted as a single
--                                    JSON object (FOR JSON PATH,
--                                    WITHOUT_ARRAY_WRAPPER) instead of a
--                                    tabular result set.
--                                12. On success, the plain-text
--                                    @PlainRefreshToken is now returned to
--                                    the caller in the JSON payload; only
--                                    the encrypted form is ever persisted.
--                                13. Spelling/wording fixes: "Login
--                                    Successfull" -> "Login successful",
--                                    "user is not in active" -> "User
--                                    account is not active", "Society is
--                                    not in active state" -> "Society is
--                                    not active", "Subscription plan
--                                    expired!" -> "Subscription plan has
--                                    expired", tidied punctuation
--                                    consistency across all messages.
--                                14. Consistent indentation / BEGIN-END
--                                    blocks throughout.
--                                15. @ipadd validation now accepts BOTH
--                                    IPv4 (dotted-quad) and IPv6
--                                    (colon-hex, with or without "::"
--                                    compression) addresses, instead of
--                                    only IPv4. Embedded IPv4-in-IPv6
--                                    notation (e.g. "::ffff:192.168.1.1")
--                                    is intentionally NOT supported -
--                                    flagged as out of scope, see note
--                                    below.
--
-- 2026-09-03   Venkata Ramana            Follow-up review. Bugs fixed / items done:
--                                 16. *** FLAGGED, NOT CHANGED - left as
--                                    commented-out code at the requester's
--                                    explicit instruction ***  Sections 3a,
--                                    3b (society status/verification
--                                    validation) and all of section 4
--                                    (subscription validation) are
--                                    commented out below. The corrected
--                                    logic described in items 1-2 above was
--                                    written but is not currently
--                                    executing, so as shipped the procedure
--                                    lets ANY user log in regardless of
--                                    whether their society is
--                                    active/verified or their subscription
--                                    has expired - this contradicts the
--                                    procedure's own stated purpose (see
--                                    Description above). Recorded here for
--                                    visibility; the commented block itself
--                                    is left untouched, so re-enabling it is
--                                    a deliberate follow-up decision for
--                                    whoever owns this proc, not something
--                                    silently changed in this pass.
--                                    [Corrected 2026-10-26: only 3a, 3b and
--                                    section 4 are commented out; the
--                                    society lookup SELECT at the top of
--                                    section 3 is still ACTIVE, because
--                                    section 5 needs @country from it.]
--                                 17. Fixed inconsistent indentation on
--                                    the "user has no active role" check
--                                    in section 2 (it started at column 0
--                                    instead of being nested under
--                                    section 2 like its siblings).
--                                 18. Standardized the JSON response into
--                                    a conventional REST envelope
--                                    (success / statusCode / message /
--                                    data.refreshToken) instead of a flat
--                                    ErrorCode/ErrorMsg/RefreshToken
--                                    object, so the shape matches what
--                                    most API clients/consumers expect
--                                    (boolean success flag, camelCase
--                                    keys, payload nested under "data").
--                                    [See item 22: the alias in the code
--                                    did not actually produce this shape
--                                    until 2026-10-26.]
--                                 19. Added a BCNF / normalization review
--                                    of the tables this procedure reads
--                                    from (see NOTE near the bottom of
--                                    this header). No schema (table DDL)
--                                    changes are made here - normalizing
--                                    the underlying tables is a schema
--                                    migration that needs its own change
--                                    request, coordinated with every
--                                    other proc/report that touches these
--                                    tables. The findings are documented
--                                    so that work can be scoped.
--
-- 2026-10-26   Venkata Ramana            Follow-up review (log vs. code reconciliation).
--                                 20. Logged an existing, previously
--                                    undocumented change: a login-access
--                                    gate. New variable @userloginaccess
--                                    (BIT, default 0) is set in section 2
--                                    from Niv_Users.login_Access
--                                    ('Y' = 1, anything else = 0). Users
--                                    without access are rejected with
--                                    "You are not allowed to do this
--                                    action." login_Access is also added to
--                                    the account-state columns listed in the
--                                    BCNF note below.
--                                 21. FIXED: the login-access gate was coded
--                                    as "ELSE IF @userloginaccess = 0"
--                                    chained to the "@uid = 0" check. When
--                                    any section-1 validation failed (bad
--                                    email, missing password, etc.), the
--                                    credential lookup was skipped, so
--                                    @userloginaccess was still its default
--                                    of 0 and the original 400 was
--                                    overwritten with a 401. Now a separate
--                                    "IF @ErrorCode IS NULL AND
--                                    @userloginaccess = 0" check, and the
--                                    status code is 403 Forbidden (the
--                                    credentials were valid; the user is
--                                    simply not permitted) instead of 401.
--                                    NOTE: this changes the status code seen
--                                    by clients for this case from 401 to
--                                    403 - confirm the app layer handles it.
--                                 22. FIXED: the response alias was
--                                    "Login_Tokens" (flat key), not the
--                                    documented data.refreshToken. Changed
--                                    to AS [data.refreshToken] so FOR JSON
--                                    PATH nests it under "data" as item 18
--                                    and the header Returns block describe.
--                                    Clients reading "Login_Tokens" must be
--                                    updated to read data.refreshToken.
--                                 23. *** FLAGGED, NOT CHANGED *** Section 5
--                                    UPDATE filters on country_code. If an
--                                    active session already exists with a
--                                    different or NULL country_code (e.g. a
--                                    mobile login with '91' followed by an
--                                    email login whose society country
--                                    resolves to a different code, or a NULL
--                                    code from a country-name mismatch), the
--                                    UPDATE matches zero rows, yet a refresh
--                                    token is still returned that was never
--                                    persisted. Related to the BCNF country
--                                    note below. Suggested fix: drop the
--                                    country_code predicate from the UPDATE
--                                    (and optionally set country_code in the
--                                    SET list), or check @@ROWCOUNT and
--                                    insert/raise an error when it is 0.
--                                 24. Corrected wording of items 1 and 16
--                                    (see inline notes above) and fixed
--                                    header fields (Create date, Modified
--                                    By, Modified date, Returns/status
--                                    codes).
-- 2026-11-23   Review pass (FCM additions + residual bugs)
--                                 25. Header Parameters block: add
--                                    @fcm_token (VARCHAR(900)) and
--                                    @device_platform (VARCHAR(200)),
--                                    both required; blank -> 400.
--                                 26. FIXED: INSERT into NIV_FCM_Device_Tokens
--                                    listed 8 columns but supplied 7 values
--                                    ('A' for isactive was missing) -> every
--                                    first-time login failed with 500.
--                                 27. FIXED: column name inconsistency
--                                    (update_on in INSERT vs updated_on in
--                                    UPDATE). Standardised on updated_on -
--                                    VERIFY against the table DDL.
--                                 28. FIXED (item 23): session UPDATE no
--                                    longer filters on country_code; it now
--                                    SETs country_code and throws if zero
--                                    rows were updated (rolled back -> 500)
--                                    so an unpersisted token is never
--                                    returned.
--                                 29. FIXED: NULL fall-through. @user_status
--                                    <> 'A' and the email/mobile verified
--                                    check evaluated to UNKNOWN on NULL
--                                    columns and let the user through.
--                                    Wrapped in ISNULL.
--                                 30. FIXED: race on session / FCM
--                                    "exists then insert" checks. Now
--                                    UPDLOCK, HOLDLOCK inside the
--                                    transaction.
--                                 31. Added SET XACT_ABORT ON.
--                                 32. *** FLAGGED, NOT CHANGED *** FCM row
--                                    is keyed on userid only (one active
--                                    token per user; a 2nd device overwrites
--                                    the 1st). Sections 3a/3b/4 remain
--                                    commented out (see item 16).
--                                 33. Section 5 CATCH block now inserts a row
--                                    into Niv_Error_Log (trace_id, procedure_
--                                    name, error_number, error_message,
--                                    error_line, created_on). Logged AFTER
--                                    ROLLBACK so the row survives, and inside
--                                    its own TRY/CATCH so a logging failure
--                                    cannot break the login response. The
--                                    client still only sees the generic 500.
--                                 34. FIXED: "Error converting data type varchar
--                                    to bigint". The FCM section used
--                                    @user_id (VARCHAR, Niv_Users.user_id)
--                                    against NIV_FCM_Device_Tokens.userid
--                                    (BIGINT). Now uses @uid (Niv_Users.id),
--                                    consistent with Niv_User_Sessions.
--
--             NOTE (flagged, intentionally NOT changed - out of scope):
--             Passwords are stored using reversible
--             EncryptByPassPhrase/DecryptByPassPhrase rather than a
--             salted, one-way hash (e.g. bcrypt/PBKDF2/Argon2). Anyone
--             with the passphrase ('KTS', itself hard-coded in this
--             procedure) can recover every user's plain-text password.
--             This is a security risk and should be revisited - it was
--             left unchanged here because switching to hashed passwords
--             changes the authentication contract for the whole
--             application and needs to be coordinated with the app layer.
--
--             NOTE (flagged, intentionally NOT changed - out of scope):
--             IPv6 validation below does not support embedded
--             IPv4-mapped notation (e.g. "::ffff:192.168.1.1") or zone
--             indices (e.g. "fe80::1%eth0"). If callers need to send
--             addresses in those forms, this should be revisited.
--
--             NOTE - BCNF / normalization review of tables read here
--             (documentation only; no DDL changed):
--               A relation is in BCNF when, for every non-trivial
--               functional dependency X -> Y, X is a superkey. Reviewing
--               the tables this procedure touches:
--                 - Niv_Society_Registrations stores a free-text
--                   `country` column, and this procedure separately
--                   looks up `country_calling_code` from Niv_Country_List
--                   BY MATCHING ON THAT TEXT (`country_name = @country`).
--                   That is a transitive dependency: soc_id -> country
--                   (text) -> country_calling_code. Two problems follow
--                   from this: (a) if the country name is ever misspelled
--                   or stored inconsistently ("USA" vs "United States")
--                   in Niv_Society_Registrations, the lookup silently
--                   returns no country code and @country_code ends up
--                   NULL for the INSERT branch; (b) it duplicates data
--                   (the country name is stored in two places instead of
--                   referenced once). Recommended fix: add a
--                   country_id / country_calling_code FK column on
--                   Niv_Society_Registrations that points directly at
--                   Niv_Country_List's key, and drop the free-text
--                   `country` column (or keep it only as a denormalized
--                   display cache, never as a join key).
--                 - Niv_Users mixes identity attributes (email, mobile,
--                   mobile_country_code, password_hash) with account
--                   state (isactive, email_verified, mobile_verified,
--                   login_Access) and society membership (soc_id,
--                   user_type) in one table. soc_id/user_type depend on
--                   the user, which is fine (Niv_Users' key -> soc_id,
--                   user_type is a valid FD), so this table is in BCNF as
--                   far as this procedure's usage shows; no anomaly
--                   observed here.
--                 - Niv_Society_Subscriptions and Niv_Subscription_Plans
--                   are already split out as separate entities (a
--                   society's subscription row vs. the plan definition
--                   it points to), which is the correct BCNF shape for
--                   that relationship - no change recommended there.
--                 - Niv_User_Sessions keys on (userid, isactive) via the
--                   application logic rather than a natural key, and
--                   stores country_code redundantly (it's derivable from
--                   the user/society at write time rather than being an
--                   attribute of the session itself). This is a common,
--                   intentional denormalization for audit/history tables
--                   (you want to know what country code was in effect
--                   AT LOGIN TIME even if the user's data changes later),
--                   so it is flagged as acceptable, not a defect.
--               Net recommendation: the one actual normalization gap is
--               the free-text country name on Niv_Society_Registrations
--               described above; everything else already matches its
--               data's natural functional dependencies.
-- =============================================================================
CREATE PROCEDURE [dbo].[USP_User_login]
    @umail           VARCHAR(100),
    @pwd             VARCHAR(100),
    @cont_code       VARCHAR(20)  = NULL,
    @ipadd           VARCHAR(500),
    @dinfo           VARCHAR(500),
    @fcm_token       VARCHAR(900),
    @device_platform VARCHAR(200)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    ------------------------------------------------------------------
    -- 0. Normalize inputs
    ------------------------------------------------------------------
    SET @umail           = LTRIM(RTRIM(ISNULL(@umail, '')));
    SET @cont_code       = LTRIM(RTRIM(ISNULL(@cont_code, '')));
    SET @pwd             = LTRIM(RTRIM(ISNULL(@pwd, '')));
    SET @ipadd           = LTRIM(RTRIM(ISNULL(@ipadd, '')));
    SET @dinfo           = LTRIM(RTRIM(ISNULL(@dinfo, '')));
    SET @device_platform = LTRIM(RTRIM(ISNULL(@device_platform, '')));
    SET @fcm_token       = LTRIM(RTRIM(ISNULL(@fcm_token, '')));
    DECLARE @ErrorMsg     VARCHAR(500) = NULL;
    DECLARE @ErrorCode    INT          = NULL;
    DECLARE @PassPhrase   VARCHAR(100) = 'KTS';
    DECLARE @IsEmailInput BIT          = CASE WHEN CHARINDEX('@', @umail) > 0 THEN 1 ELSE 0 END;
    DECLARE @MobileMinLen INT;
    DECLARE @MobileMaxLen INT;
    DECLARE @uid                    BIGINT       = 0;
    DECLARE @soc_id                 BIGINT       = 0;
    DECLARE @user_id                VARCHAR(100);
    DECLARE @email_verified         VARCHAR(50);
    DECLARE @mobile_verified        VARCHAR(50);
    DECLARE @user_status            VARCHAR(20);
    DECLARE @user_type              VARCHAR(50);
    DECLARE @soc_status             VARCHAR(20);
    DECLARE @sub_plan               BIGINT       = 0;
    DECLARE @soc_mail_verify_stat   VARCHAR(20);
    DECLARE @soc_mobile_verify_stat VARCHAR(20);
    DECLARE @bcycle                 INT          = 0;
    DECLARE @country                VARCHAR(100);
    DECLARE @country_code           VARCHAR(10);
    DECLARE @userloginaccess        BIT          = 0;
    DECLARE @PlainRefreshToken     VARCHAR(500);
    DECLARE @EncryptedRefreshToken VARBINARY(MAX);
    ------------------------------------------------------------------
    -- 1. Basic input validation (all -> 400 Bad Request)
    ------------------------------------------------------------------
    IF @ErrorCode IS NULL AND @umail = ''
    BEGIN
        SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Please enter your email address or mobile number';
    END
    IF @ErrorCode IS NULL AND @IsEmailInput = 1
       AND (
                @umail NOT LIKE '%_@__%.__%'
             OR @umail LIKE '%[ ]%'
             OR @umail LIKE '%@%@%'
             OR LEN(@umail) > 254
           )
    BEGIN
        SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Please enter a valid email address';
    END
    IF @ErrorCode IS NULL AND @IsEmailInput = 0 AND @cont_code = ''
    BEGIN
        SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Please enter a country code';
    END
    IF @ErrorCode IS NULL AND @IsEmailInput = 0 AND @umail LIKE '%[^0-9]%'
    BEGIN
        SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Please enter a valid mobile number';
    END
    IF @ErrorCode IS NULL AND @IsEmailInput = 0
    BEGIN
        SELECT
            @MobileMinLen = MobileMinLength,
            @MobileMaxLen = MobileMaxLength
        FROM Niv_Country_List WITH (NOLOCK)
        WHERE country_calling_code = @cont_code
          AND status = 'A';
        IF @MobileMinLen IS NULL
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'Please enter a valid country code';
        END
        ELSE IF LEN(@umail) NOT BETWEEN @MobileMinLen AND @MobileMaxLen
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'Please enter a valid mobile number';
        END
    END
    IF @ErrorCode IS NULL AND @pwd = ''
    BEGIN
        SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Please enter your password';
    END
    IF @ErrorCode IS NULL AND @ipadd = ''
    BEGIN
        SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Request declined';
    END
    IF @ErrorCode IS NULL AND @device_platform = ''
    BEGIN
        SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Request declined';
    END
    IF @ErrorCode IS NULL AND @fcm_token = ''
    BEGIN
        SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Request declined';
    END
    -- IP format: IPv4 or IPv6 (no IPv4-mapped / zone index support)
    IF @ErrorCode IS NULL
    BEGIN
        DECLARE @IsValidIP     BIT = 0;
        DECLARE @ColonCount    INT = LEN(@ipadd) - LEN(REPLACE(@ipadd, ':', ''));
        DECLARE @DblColonCount INT;
        DECLARE @V6Left        VARCHAR(500);
        DECLARE @V6Right       VARCHAR(500);
        DECLARE @V6Pos         INT;
        IF @ipadd LIKE '%.%' AND @ColonCount = 0
        BEGIN
            IF @ipadd LIKE '[0-9]%.[0-9]%.[0-9]%.[0-9]%'
               AND (LEN(@ipadd) - LEN(REPLACE(@ipadd, '.', ''))) = 3
               AND @ipadd NOT LIKE '%[^0-9.]%'
               AND @ipadd NOT LIKE '%..%'
               AND @ipadd NOT LIKE '.%' AND @ipadd NOT LIKE '%.'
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
            IF @ipadd NOT LIKE '%[^0-9A-Fa-f:]%'
               AND @ipadd NOT LIKE '%:::%'
            BEGIN
                SET @DblColonCount = (LEN(@ipadd) - LEN(REPLACE(@ipadd, '::', ''))) / 2;
                IF @DblColonCount = 1
                BEGIN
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
                    IF @ipadd NOT LIKE ':%' AND @ipadd NOT LIKE '%:'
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
            END
        END
        IF @IsValidIP = 0
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'Request declined';
        END
    END
    IF @ErrorCode IS NULL AND @dinfo = ''
    BEGIN
        SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Request declined';
    END
    ------------------------------------------------------------------
    -- 2. Credential lookup
    ------------------------------------------------------------------
    IF @ErrorCode IS NULL
    BEGIN
        SELECT
            @uid             = id,
            @user_id         = user_id,
            @email_verified  = email_verified,
            @mobile_verified = mobile_verified,
            @user_status     = isactive,
            @soc_id          = soc_id,
            @user_type       = user_type,
            @userloginaccess = CASE WHEN login_Access = 'Y' THEN 1 ELSE 0 END
        FROM Niv_Users WITH (NOLOCK)
        WHERE
        (
            (
                CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, mobile_number)) = @umail
                AND mobile_Country_Code = @cont_code
            )
            OR
            (
                CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, email)) = @umail
            )
        )
        AND CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, Password_hash))
                COLLATE Latin1_General_100_CS_AS = @pwd;
    END
    -- 2a. Not found / bad credentials -> 401
    IF @ErrorCode IS NULL AND @uid = 0
    BEGIN
        SET @ErrorCode = 401;
        SET @ErrorMsg  = 'Invalid credentials';
    END
    -- 2a-1. Login access gate -> 403
    IF @ErrorCode IS NULL AND @userloginaccess = 0
    BEGIN
        SET @ErrorCode = 403;
        SET @ErrorMsg  = 'You are not allowed to do this action.';
    END
    -- 2b. Account not active -> 403  [ISNULL: NULL status must not pass]
    IF @ErrorCode IS NULL AND ISNULL(@user_status, '') <> 'A'
    BEGIN
        SET @ErrorCode = 403;
        SET @ErrorMsg  = 'User account is not active';
    END
    -- 2c. At least one of email/mobile verified -> 403  [ISNULL: NULLs must not pass]
    IF @ErrorCode IS NULL
       AND ISNULL(@email_verified, '')  <> 'Y'
       AND ISNULL(@mobile_verified, '') <> 'Y'
    BEGIN
        SET @ErrorCode = 403;
        SET @ErrorMsg  = 'User details are not verified';
    END
    -- 2d. If roles exist, at least one must be active -> 403
    IF @ErrorCode IS NULL
       AND EXISTS (
                SELECT 1
                FROM Niv_User_Roles WITH (NOLOCK)
                WHERE user_id = @uid
           )
       AND NOT EXISTS (
                SELECT 1
                FROM Niv_User_Roles WITH (NOLOCK)
                WHERE user_id = @uid
                  AND isactive = 'A'
           )
    BEGIN
        SET @ErrorCode = 403;
        SET @ErrorMsg  = 'User is not active role';
    END
    ------------------------------------------------------------------
    -- 3. Society lookup and validation
    ------------------------------------------------------------------
    IF @ErrorCode IS NULL
    BEGIN
        SELECT
            @soc_status             = isactive,
            @sub_plan               = subscription_pal,
            @soc_mail_verify_stat   = IsMailVerified,
            @soc_mobile_verify_stat = IsMobileVerified,
            @country                = country
        FROM Niv_Society_Registrations WITH (NOLOCK)
        WHERE soc_id = @soc_id;
    END
    -- 3a. Society not active -> 403   [left commented out - see item 16]
    --IF @ErrorCode IS NULL AND @soc_status <> 'A'
    --BEGIN
    --    SET @ErrorCode = 403;
    --    SET @ErrorMsg  = 'Society is not active';
    --END
    ---- 3b. Society must have at least one of mail/mobile verified -> 403
    --IF @ErrorCode IS NULL AND @soc_mail_verify_stat <> 'Y' AND @soc_mobile_verify_stat <> 'Y'
    --BEGIN
    --    SET @ErrorCode = 403;
    --    SET @ErrorMsg  = 'Society details are not verified';
    --END
    --------------------------------------------------------------------
    ---- 4. Subscription validation   [left commented out - see item 16]
    --------------------------------------------------------------------
    --IF @ErrorCode IS NULL
    --   AND NOT EXISTS (
    --            SELECT 1
    --            FROM Niv_Society_Subscriptions WITH (NOLOCK)
    --            WHERE society_id = @soc_id
    --              AND status     = 'A'
    --              AND end_date  >= GETDATE()
    --       )
    --BEGIN
    --    SET @ErrorCode = 402;
    --    SET @ErrorMsg  = 'Subscription plan has expired';
    --END
    --IF @ErrorCode IS NULL
    --BEGIN
    --    SELECT TOP (1) @bcycle = billing_cycle
    --    FROM Niv_Society_Subscriptions WITH (NOLOCK)
    --    WHERE society_id = @soc_id
    --      AND status = 'A';
    --END
    --IF @ErrorCode IS NULL
    --   AND NOT EXISTS (
    --            SELECT 1
    --            FROM Niv_Subscription_Plans WITH (NOLOCK)
    --            WHERE is_active = 'A'
    --              AND subscription_plan_id = @sub_plan
    --       )
    --BEGIN
    --    SET @ErrorCode = 403;
    --    SET @ErrorMsg  = 'Subscription plan is not active';
    --END
    ------------------------------------------------------------------
    -- 5. Issue/refresh session + FCM token (transactional)
    ------------------------------------------------------------------
    IF @ErrorCode IS NULL
    BEGIN
        BEGIN TRY
            SET @PlainRefreshToken     = CONCAT(@uid, '_refresh_', CONVERT(VARCHAR(64), CRYPT_GEN_RANDOM(32), 2));
            SET @EncryptedRefreshToken = EncryptByPassPhrase(@PassPhrase, @PlainRefreshToken);
            IF @IsEmailInput = 1
            BEGIN
                SELECT @country_code = country_calling_code
                FROM Niv_Country_List WITH (NOLOCK)
                WHERE status = 'A'
                  AND country_name = @country;
            END
            ELSE
            BEGIN
                SET @country_code = @cont_code;
            END
            BEGIN TRAN;
            -- UPDLOCK/HOLDLOCK: stop two concurrent logins both seeing
            -- "no active session" and inserting duplicates.
            IF NOT EXISTS (
                    SELECT 1
                    FROM Niv_User_Sessions WITH (UPDLOCK, HOLDLOCK)
                    WHERE userid = @uid
                      AND isactive = 'A'
                )
            BEGIN
                INSERT INTO Niv_User_Sessions WITH (ROWLOCK)
                    (userid, soc_id, session_token, refresh_token, device_info,
                     ipaddress, country_code, login_method, created_on,
                     lastactivity_On, expires_on, isactive, revoked_on)
                VALUES
                    (@uid, @soc_id, @EncryptedRefreshToken, @EncryptedRefreshToken, @dinfo,
                     @ipadd, @country_code, 'M', GETDATE(),
                     GETDATE(), DATEADD(DAY, 1, GETDATE()), 'A', CAST(0 AS DATETIME));
            END
            ELSE
            BEGIN
                -- [Fixed item 28] no country_code predicate; country_code is
                -- refreshed instead (kept as-is if we could not resolve one).
                UPDATE Niv_User_Sessions WITH (ROWLOCK)
                SET
                    refresh_token   = @EncryptedRefreshToken,
                    device_info     = @dinfo,
                    ipaddress       = @ipadd,
                    country_code    = ISNULL(@country_code, country_code),
                    lastactivity_On = GETDATE(),
                    expires_on      = DATEADD(DAY, 1, GETDATE())
                WHERE userid = @uid
                  AND isactive = 'A';
                -- Never return a token that was not persisted.
                IF @@ROWCOUNT = 0
                    THROW 50001, 'Session refresh updated no rows', 1;
            END
            -- FCM device token upsert
            IF NOT EXISTS (
                    SELECT 1
                    FROM NIV_FCM_Device_Tokens WITH (UPDLOCK, HOLDLOCK)
                    WHERE userid = @uid
                      AND isactive = 'A'
                )
            BEGIN
                -- [Fixed item 26] 'A' added so values match the 8 columns.
                -- [Fixed item 34] userid is BIGINT: use @uid (Niv_Users.id),
                -- not @user_id (VARCHAR) -> "varchar to bigint" error.
                INSERT INTO NIV_FCM_Device_Tokens WITH (ROWLOCK)
                    (userid, fcm_token, device_platform, dinfo, ipadd, isactive, created_on, updated_on)
                VALUES
                    (@uid, @fcm_token, @device_platform, @dinfo, @ipadd, 'A', GETDATE(), CAST(0 AS DATETIME));
            END
            ELSE
            BEGIN
                UPDATE NIV_FCM_Device_Tokens WITH (ROWLOCK)
                SET fcm_token       = @fcm_token,
                    device_platform = @device_platform,
                    dinfo           = @dinfo,
                    ipadd           = @ipadd,
                    updated_on      = GETDATE()
                WHERE userid   = @uid
                  AND isactive = 'A';
            END
            COMMIT TRAN;
            SET @ErrorCode = 200;
            SET @ErrorMsg  = 'Login successful';
        END TRY
        BEGIN CATCH
            -- Capture error details FIRST, before anything can change them.
            DECLARE @LogProc    NVARCHAR(400)  = COALESCE(ERROR_PROCEDURE(), OBJECT_NAME(@@PROCID), N'USP_User_login');
            DECLARE @LogNumber  INT            = ERROR_NUMBER();
            DECLARE @LogMessage NVARCHAR(4000) = ERROR_MESSAGE();
            DECLARE @LogLine    INT            = ERROR_LINE();
            -- Roll back before logging so the log row is not undone with
            -- the failed transaction.
            IF @@TRANCOUNT > 0
                ROLLBACK TRAN;
            SET @PlainRefreshToken = NULL;
            SET @ErrorCode = 500;
            SET @ErrorMsg  = 'An unexpected error occurred while processing the login';
            -- Write to Niv_Error_Log. Wrapped in its own TRY/CATCH so a
            -- logging failure can never break the response to the caller.
            BEGIN TRY
                INSERT INTO Niv_Error_Log
                    (trace_id, procedure_name, error_number, error_message, error_line, created_on)
                VALUES
                    (NEWID(), @LogProc, @LogNumber, @LogMessage, @LogLine, GETDATE());
            END TRY
            BEGIN CATCH
                -- Intentionally swallowed.
            END CATCH
        END CATCH
    END
    ------------------------------------------------------------------
    -- 6. Response (single JSON object, REST envelope)
    ------------------------------------------------------------------
    SELECT
        CASE WHEN @ErrorCode = 200 THEN CAST(1 AS BIT) ELSE CAST(0 AS BIT) END AS success,
        @ErrorCode                                                            AS statusCode,
        @ErrorMsg                                                             AS message,
        CASE WHEN @ErrorCode = 200 THEN @PlainRefreshToken ELSE NULL END      AS [data.refreshToken]
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES;
END
GO
