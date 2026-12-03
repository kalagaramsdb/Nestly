/****** Object:  StoredProcedure [dbo].[USP_Admin_Login]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
/* =============================================================================
   Procedure   : USP_Admin_Login
   Author      : Venkata Ramana
   Created     : Venkata Ramana
   Modified    : 2026-08-11 - Bug fixes, normalization, try/catch,
                 transaction handling, role lookup, last_login_at tracking
                 (see change log below)
   Modified    : 2026-08-21 - Added @cont_code parameter + validation
                 (see change log item 16 below)
   Modified    : 2026-10-10 - Added Role_Id and Permissions array to the
                 login response (see change log item 17 below)
   Modified    : 2026-10-22 - Audit log insert fixed: old/new JSON populated
                 and moved inside the transaction (see change log item 18)
   Purpose     : Authenticates an admin user by email/mobile + password,
                 issues (or rotates) a refresh token, and persists the
                 admin session.
   Parameters  : @umail     - Email address or mobile number used to log in
                 @cont_code - Country code. Compulsory when @umail is a
                              mobile number; expected to be null/blank
                              (passed by the backend) when @umail is an
                              email address.
                 @pwd       - Plain-text password supplied by the caller
                 @ipadd     - Caller's IP address (stored for audit)
                 @society   - Society/tenant id. Empty string defaults to '1'.
                 @dinfo     - Device info string (stored for audit)
   Returns     : A single JSON object with at least a Status field holding
                 an HTTP-style status code:
                     200 - Login successful
                     400 - Bad request (missing required input)
                     401 - Unauthorized (bad credentials / unverified / bad society)
                     500 - Unexpected server error (see Message for detail)
   Change log (bug fixes applied across revisions)
   -------------------------------------------------
   1. CRITICAL: The admin-authentication block was guarded by
      `IF @ErrorMsg IS NOT NULL ... RETURN` followed immediately by another
      `IF @ErrorMsg IS NOT NULL BEGIN ... END`. Since the first block already
      returns whenever @ErrorMsg is set, the second block's condition could
      never be true past that point - the entire login/session logic was
      dead code. Fixed to `IF @ErrorMsg IS NULL`.
   2. @AdminId (used inside the token CONCAT) was never assigned - only the
      differently-cased @adminid was declared/populated. Consolidated to a
      single, consistently-cased @AdminId variable throughout.
   3. `expires_at` was computed with DATEADD(DAY, @session_mins, ...) even
      though the source column is `session_timeout_mins` (minutes, not
      days). Fixed to DATEADD(MINUTE, ...).
   4. `revoked_at` was being set to GETDATE() on every INSERT and UPDATE,
      which marks a brand-new/refreshed session as revoked the instant it
      is created. Current behaviour: INSERT uses the sentinel zero-date
      (CONVERT(DATETIME, 0)); the UPDATE (rotation) branch stamps GETDATE().
      NOTE: confirm this matches how the app checks revocation.
   5. Clarified the Niv_Users lookup key: Niv_Users.id is the primary key,
      and Niv_Admin_Users.user_id is a foreign key referencing that id
      (Niv_Users also has a separate, optional `user_id` display/username
      column, which is unrelated). All lookups consistently join on
      Niv_Users.id <-> Niv_Admin_Users.user_id.
   6. Consolidated five separate full-table decrypt/scan queries against
      Niv_Users into a single query that captures the match/verification
      flags in one pass.
   7. Token generation switched from NEWID() to CRYPT_GEN_RANDOM(32), which
      provides 256 bits of cryptographically strong randomness.
   8. Wrapped the session INSERT/UPDATE + token generation in an explicit
      transaction with TRY/CATCH, so a mid-operation failure cannot leave
      a half-written session row.
   9. HTTP status codes re-classified: missing input fields now return 400
      instead of 401.
  10. Spelling corrections and PascalCase normalization of local aliases.
  11. Fixed "Error converting data type varchar to bigint" in the CASE
      expression by explicitly casting user_id to VARCHAR.
  12. last_login_at update de-duplicated into a single UPDATE.
  13. Added role lookup (@RoleId / @RoleName); Role_Name in success payload.
  14. Distinguished the "missing device info" message from the generic
      "missing IP address" message.
  15. Added detailed inline comments throughout for maintainability.
  16. @cont_code validated and used. @umail is treated as a mobile number if
      it does NOT contain '@'; in that case @cont_code is compulsory (400 if
      missing) and must match Niv_Users.mobile_Country_Code. For email
      logins @cont_code is not validated and not used.
  17. Success payload includes Role_Id and a Permissions array
      (module_group, module_name, action). Role 1 (Super Admin) receives
      every row in Niv_Permissions; other roles receive only rows mapped in
      Niv_Role_Permissions. Embedded with JSON_QUERY as a real JSON array.
  18. Audit log (Niv_Admin_Audit_Logs):
        - old_value_json / new_value_json were empty (syntax error). Now
          populated: OLD = last_login_at + previous session ip/device/expiry
          (captured BEFORE the session is changed); NEW = last_login_at,
          role_id + new session ip/device/expiry (captured AFTER).
        - The insert was after COMMIT and after the final SELECT but still
          inside TRY, so a failure would return a second (500) result set
          after a successful login. Moved inside the transaction, before
          COMMIT, so the audit row and the session change succeed or fail
          together.
        - Passwords and refresh tokens are never written to the audit JSON.
   NOTE (flagged, not changed): `Password_hash` is being decrypted via
   DecryptByPassPhrase rather than compared as a one-way hash. If this
   column is meant to be an irreversible hash, passwords should be hashed
   with a salted algorithm (e.g. bcrypt/PBKDF2) on the app side and compared
   hash-to-hash. Reversible encryption of passwords is a security risk.
============================================================================= */
CREATE PROCEDURE [dbo].[USP_Admin_Login]
    @umail   VARCHAR(500),
    @cont_code varchar(20) = '',
    @pwd     VARCHAR(500),
    @ipadd   VARCHAR(500),
    @society VARCHAR(50),
    @dinfo   VARCHAR(500)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;   -- Ensures any error inside a transaction auto-rolls-back safely
    -- ---------------------------------------------------------------------
    -- Normalize inputs
    -- ---------------------------------------------------------------------
    SET @umail     = LTRIM(RTRIM(ISNULL(@umail, '')));
    SET @cont_code = LTRIM(RTRIM(ISNULL(@cont_code, '')));
    SET @pwd       = LTRIM(RTRIM(ISNULL(@pwd, '')));
    SET @ipadd     = LTRIM(RTRIM(ISNULL(@ipadd, '')));
    SET @society   = LTRIM(RTRIM(ISNULL(@society, '')));
    SET @dinfo     = LTRIM(RTRIM(ISNULL(@dinfo, '')));
    -- ---------------------------------------------------------------------
    -- Local working variables
    -- ---------------------------------------------------------------------
    DECLARE @ErrorMsg    VARCHAR(500)  = NULL;
    DECLARE @ErrorCode   INT           = NULL;   -- Holds the HTTP-style status code
    DECLARE @PassPhrase  VARCHAR(100)  = 'KTS';
    DECLARE @UserId          VARCHAR(100);
    DECLARE @AdminId         BIGINT;
    DECLARE @RoleId          BIGINT;
    DECLARE @RoleName        VARCHAR(100);
    DECLARE @SessionMins     BIGINT;
    DECLARE @PermissionsJson NVARCHAR(MAX);      -- JSON array of the role's permissions
    DECLARE @OldJson         NVARCHAR(MAX);      -- Audit: admin/session state BEFORE this login
    DECLARE @NewJson         NVARCHAR(MAX);      -- Audit: admin/session state AFTER this login
    declare @soc_status varchar(10)
    DECLARE @IsMobileMatch    BIT = 0;
    DECLARE @IsEmailMatch     BIT = 0;
    DECLARE @IsMobileVerified BIT = 0;
    DECLARE @IsEmailVerified  BIT = 0;
    declare @user_status varchar(10)
    declare @soc_id bigint
    -- Detects whether @umail was supplied as an email address (contains '@')
    -- vs a mobile number, so we know whether @cont_code is required.
    DECLARE @IsEmailInput BIT = CASE WHEN CHARINDEX('@', @umail) > 0 THEN 1 ELSE 0 END;
    DECLARE @PlainRefreshToken     VARCHAR(500);  -- Plain-text token returned to the caller
    DECLARE @EncryptedRefreshToken VARBINARY(MAX); -- Encrypted form persisted in the DB
    -- ---------------------------------------------------------------------
    -- Basic required-field validation -> 400 Bad Request
    -- ---------------------------------------------------------------------
    IF @umail = ''
    BEGIN
        SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Please enter user mail address';
    END
    ELSE IF @IsEmailInput = 0 AND @cont_code = ''
    BEGIN
        -- Country code is compulsory when logging in with a mobile number.
        SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Please enter country code';
    END
    ELSE IF @pwd = ''
    BEGIN
        SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Please enter password';
    END
    ELSE IF @ipadd = ''
    BEGIN
        SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Process declined';   -- Intentionally generic
    END
    ELSE IF @dinfo = ''
    BEGIN
        SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Please provide device information';
    END
    ELSE IF @society = ''
    BEGIN
        SET @society = '1';   -- Default society/tenant when none supplied
    END
    -- ---------------------------------------------------------------------
    -- Society validity check -> 401 Unauthorized
    -- (Society '1' is treated as the default/global tenant and skips this check)
    -- ---------------------------------------------------------------------
    IF @ErrorMsg IS NULL AND @society != '1'
    BEGIN
        IF NOT EXISTS (
            SELECT 1
            FROM Niv_Society_Registrations WITH (ROWLOCK)
            WHERE soc_id = @society AND isactive = 'A'
        )
        BEGIN
            SET @ErrorCode = 401;
            SET @ErrorMsg  = 'Invalid society or society is inactive';
        END
    END
    -- ---------------------------------------------------------------------
    -- Locate the user by email OR mobile number, and capture:
    --   - which channel matched (mobile / email)
    --   - whether that channel is verified
    -- in a single pass instead of five separate decrypt/scan queries.
    -- @UserId is set to Niv_Users.id (the primary key), which is what
    -- Niv_Admin_Users.user_id references as a foreign key.
    -- ---------------------------------------------------------------------
    IF @ErrorMsg IS NULL
    BEGIN
        SELECT @soc_status = isactive, @soc_id = soc_id
            FROM Niv_Society_Registrations WITH (ROWLOCK)
            WHERE soc_id = @society AND isactive = 'A'
        SELECT TOP (1)
            @UserId            = id,
            @IsMobileMatch     = CASE WHEN CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, mobile_number)) = @umail
                                        AND mobile_Country_Code = @cont_code THEN 1 ELSE 0 END,
            @IsEmailMatch      = CASE WHEN CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, email))         = @umail THEN 1 ELSE 0 END,
            @IsMobileVerified  = CASE WHEN mobile_verified = 'Y' THEN 1 ELSE 0 END,
            @IsEmailVerified   = CASE WHEN email_verified  = 'Y' THEN 1 ELSE 0 END,
            @user_status = isactive
        FROM Niv_Users WITH (NOLOCK)
        WHERE soc_id = @society
          AND isactive = 'A'
          AND (
                (CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, mobile_number)) = @umail
                 AND mobile_Country_Code = @cont_code)
                OR CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, email)) = @umail
              );
        IF @UserId IS NULL
        BEGIN
            SET @ErrorCode = 401;
            SET @ErrorMsg  = 'Invalid email or mobile number';
        END
        ELSE IF @IsMobileMatch = 1 AND @IsMobileVerified = 0
        BEGIN
            SET @ErrorCode = 401;
            SET @ErrorMsg  = 'Mobile not verified';
        END
        ELSE IF @IsEmailMatch = 1 AND @IsEmailVerified = 0
        BEGIN
            SET @ErrorCode = 401;
            SET @ErrorMsg  = 'Email not verified';
        END
    END
    -- ---------------------------------------------------------------------
    -- If any validation/lookup failed above, return the error now.
    -- ---------------------------------------------------------------------
    IF @ErrorMsg IS NOT NULL
    BEGIN
        SELECT (
            SELECT
                @ErrorCode AS Status,
                @ErrorMsg  AS Message
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        ) AS Result;
        RETURN;
    END
    -- ---------------------------------------------------------------------
    -- Password check + session issuance.
    -- ---------------------------------------------------------------------
    IF @ErrorMsg IS NULL
    BEGIN
        IF EXISTS (
            SELECT 1
            FROM Niv_Admin_Users WITH (NOLOCK)
            WHERE user_id = @UserId
              AND is_active = 'A'
              AND CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, Password_hash)) COLLATE Latin1_General_100_CS_AS = @pwd
        )
        BEGIN
            BEGIN TRY
                BEGIN TRANSACTION;
                -- Fetch admin id, configured session length (minutes), and role id
                SELECT
                    @AdminId     = admin_user_id,
                    @SessionMins = session_timeout_mins,
                    @RoleId      = role_id
                FROM Niv_Admin_Users WITH (NOLOCK)
                WHERE user_id = @UserId AND is_active = 'A';
                -- Resolve the role name for the response payload
                SELECT @RoleName = name
                FROM Niv_Roles WITH (NOLOCK)
                WHERE role_id = @RoleId AND isactive = 'A';
                -- Resolve a display identifier for the response payload:
                -- prefer the username (Niv_Users.user_id), fall back to name.
                -- (Explicit CAST to VARCHAR avoids varchar->bigint conversion error.)
                SELECT @UserId = CASE WHEN user_id IS NOT NULL THEN CAST(user_id AS VARCHAR(100)) ELSE name END
                FROM Niv_Users WITH (NOLOCK)
                WHERE id = @UserId;
                -- -----------------------------------------------------------------
                -- AUDIT: capture the OLD state BEFORE the session is changed.
                -- Contains the previous last_login_at and the previous session's
                -- ip/device/expiry (all NULL on a first-ever login).
                -- No password or token is ever included.
                -- -----------------------------------------------------------------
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
                -- Generate a cryptographically strong refresh token.
                SET @PlainRefreshToken     = CONCAT(@AdminId, '_refresh_', CONVERT(VARCHAR(64), CRYPT_GEN_RANDOM(32), 2));
                SET @EncryptedRefreshToken = EncryptByPassPhrase(@PassPhrase, @PlainRefreshToken);
                IF NOT EXISTS (SELECT 1 FROM Niv_Admin_Sessions WITH (NOLOCK) WHERE admin_user_id = @AdminId)
                BEGIN
                    -- No existing session row for this admin: create one.
                    -- revoked_at uses the sentinel zero-date (1900-01-01) to mean
                    -- "never rotated/revoked yet", rather than NULL.
                    INSERT INTO Niv_Admin_Sessions WITH (ROWLOCK)
                        (admin_user_id, session_token, device_info, ip_address, started_at, expires_at, revoked_at, soc_id)
                    VALUES
                        (@AdminId, @EncryptedRefreshToken, @dinfo, @ipadd, GETDATE(), DATEADD(MINUTE, @SessionMins, GETDATE()), CONVERT(DATETIME, 0), @soc_id);
                END
                ELSE
                BEGIN
                    -- Existing session row: rotate the token and refresh its lifetime.
                    -- started_at is intentionally left unchanged on refresh.
                    UPDATE Niv_Admin_Sessions WITH (ROWLOCK)
                    SET session_token = @EncryptedRefreshToken,
                        ip_address    = @ipadd,
                        device_info   = @dinfo,
                        soc_id = @soc_id,
                        --started_at    = GETDATE(),
                        expires_at    = DATEADD(MINUTE, @SessionMins, GETDATE()),
                        revoked_at    = GETDATE()   -- Marks when this token was superseded by rotation
                    WHERE admin_user_id = @AdminId;
                END
                -- Track last login time for the admin.
                UPDATE Niv_Admin_Users
                SET last_login_at = GETDATE()
                WHERE admin_user_id = @AdminId AND is_active = 'A';
                -- -----------------------------------------------------------------
                -- Build the permissions array for the response.
                -- Role 1 (Super Admin) receives every permission; every other role
                -- receives only the permissions mapped in Niv_Role_Permissions.
                -- -----------------------------------------------------------------
                SET @PermissionsJson = (
                    SELECT p.module_group,
                           p.module_name,
                           p.action
                    FROM dbo.Niv_Permissions p WITH (NOLOCK)
                    WHERE @RoleId = 1
                       OR EXISTS (SELECT 1
                                  FROM dbo.Niv_Role_Permissions rp WITH (NOLOCK)
                                  WHERE rp.role_id = @RoleId
                                    AND rp.permission_id = p.permission_id)
                    ORDER BY p.module_group, p.module_name, p.action
                    FOR JSON PATH
                );
                SET @PermissionsJson = ISNULL(@PermissionsJson, '[]');   -- never return null
                -- -----------------------------------------------------------------
                -- AUDIT: capture the NEW state (after the session + last_login_at
                -- changes) and write the audit row INSIDE the transaction, so the
                -- audit entry and the session change succeed or fail together.
                -- -----------------------------------------------------------------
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
                INSERT INTO Niv_Admin_Audit_Logs WITH (ROWLOCK)
                    (admin_user_id, society_id, action, module_name, entity_type, entity_id,
                     old_value_json, new_value_json, ip_address, user_agent, created_at)
                VALUES
                    (@AdminId, @soc_id, 'LOGIN', 'LOGIN', 'ADMIN', @AdminId,
                     @OldJson, @NewJson, @ipadd, @dinfo, GETDATE());
                COMMIT TRANSACTION;
                SELECT (
                    SELECT
                        200                          AS Status,
                        --@UserId                      AS UserId,
                        --@RoleId                      AS Role_Id,
                        --@RoleName                    AS Role_Name,
                        @PlainRefreshToken           AS RefreshToken,
                        --@soc_status                  AS societyStatus,
                        --@user_status                 AS UserStatus,
                        JSON_QUERY(@PermissionsJson) AS Permissions,   -- keeps it a real array, not an escaped string
                        'Login successful'           AS Message
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                ) AS Result;
            END TRY
            BEGIN CATCH
                IF XACT_STATE() <> 0
                    ROLLBACK TRANSACTION;
                SELECT (
                    SELECT
                        500                       AS Status,
                        ERROR_MESSAGE()           AS Message
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                ) AS Result;
            END CATCH
        END
        ELSE
        BEGIN
            -- Password did not match
            SELECT (
                SELECT
                    401            AS Status,
                    'Login failed' AS Message
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            ) AS Result;
        END
    END
END
GO
