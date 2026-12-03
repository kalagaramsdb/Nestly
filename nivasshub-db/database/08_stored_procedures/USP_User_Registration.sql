/****** Object:  StoredProcedure [dbo].[USP_User_Registration]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================================================
-- Author:          Venkata Ramana
-- Created by:      Venkata Ramana
-- Create date:     2026-09-21
-- Modified by:     Venkata Ramana
-- Modified date:   2026-10-14
--
-- Description:     Registers a new resident/user against a
--                  Society -> Tower -> Floor -> Unit hierarchy.
--
--                  Processing order:
--                    1. Normalise inputs (trim, NULL -> default).
--                    2. Validate mandatory fields, mobile and email format
--                       (400 Bad Request).
--                    3. Validate reference data - country, state, society,
--                       tower, floor, unit, role, sub role, category
--                       (404 Not Found).
--                    4. Duplicate checks (409 Conflict):
--                         - e-mail already attached to a user
--                         - mobile number already attached to a user
--                         - unit already has an owner resident
--                           (owner registrations only)
--                    5. In ONE transaction: create the user, resident,
--                       unit-ownership record, user role, user role details,
--                       two OTPs (e-mail + mobile) and a registration token
--                       (201 Created).
--                    6. Return a single JSON response envelope.
--
--                  Allowed roles: 6 (owner) and 7 (tenant).
--                  The user's sub role (and, for sub roles 1, 2 and 3, the sub
--                  role category) is stored in NIV_User_Role_Details.
--                  Niv_Units_Ownership has no ownership-type column; owner vs
--                  tenant is recorded in Niv_Residents.resident_type, and that
--                  column is also what the "unit already has an owner" check
--                  uses.
--
-- Parameters:      @fname          - User's full name
--                  @mobilenumber   - Mobile number (national significant no.,
--                                    digits only)
--                  @mob_cont_code  - Mobile country calling code (e.g. '91')
--                  @email          - Email address
--                  @country        - Country code
--                  @state          - Province / state id
--                  @city           - City
--                  @socid          - Society id
--                  @towerid        - Tower id
--                  @floorid        - Floor id
--                  @unitnumber     - Unit id / number
--                  @user_role      - Role id (6 = owner, 7 = tenant)
--                  @unit_branch    - Branch of the unit
--                  @ipaddress      - Caller IP address (audit trail)
--                  @user_agent     - Caller user agent (audit trail)
--                  @sub_role       - Sub role id (mandatory)
--                  @sub_role_cat   - Sub role category id (mandatory when
--                                    @sub_role is 1, 2 or 3; otherwise optional)
--
-- Returns:         A single row / single column ("Response") containing a
--                  JSON document shaped as:
--                  {
--                      "success":    <bit>,
--                      "statusCode": <int>,          -- standard HTTP status code
--                      "message":    <string>,
--                      "data": {                     -- only on 201, else null
--                          "email":                      <string>,
--                          "mobileNumber":               <string>,
--                          "mobileCountryCode":          <string>,
--                          "emailOtp":                   <string>,
--                          "mobileOtp":                  <string>,
--                          "emailVerificationRequired":  <bit>,
--                          "mobileVerificationRequired": <bit>,
--                          "registrationToken":          <string>
--                      } | null,
--                      "errors": [                   -- empty array on 201
--                          { "code": <string>, "field": <string|null>,
--                            "message": <string> }
--                      ],
--                      "timestamp":  <string>        -- UTC, ISO-8601
--                  }
--
-- HTTP status codes used:
--                  201  Created               - brand-new user created, OTPs issued
--                  400  Bad Request           - missing / malformed input
--                  404  Not Found             - a referenced entity (country,
--                                               state, society, tower, floor,
--                                               unit, role, sub role, category)
--                                               does not exist or is not active
--                  409  Conflict              - e-mail and/or mobile already
--                                               attached to a user, or the unit
--                                               already has an owner resident
--                  500  Internal Server Error - unexpected / DB error (see CATCH)
--
-- SECURITY NOTE:   Returning the raw OTP in the response payload (per the
--                  explicit requirement) is NOT recommended for production -
--                  OTPs should normally travel only out-of-band via the
--                  SMS / e-mail gateway. Left in as requested; consider
--                  dropping "emailOtp" / "mobileOtp" from the payload once the
--                  notification service is wired in.
-- =============================================================================
-- Change Log
-- -----------------------------------------------------------------------------
-- Date          Author                  Change Description
-- ------------  ----------------------  -----------------------------------
-- 2026-09-21    Venkata Ramana          Initial version; TRY/CATCH + transaction,
--                                       short-circuited validation, HTTP-style
--                                       status codes, single JSON response.
-- 2026-09-23    Venkata Ramana          * BUG FIX (Msg 264 x3): removed duplicated
--                                         column names in the INSERTs.
-- 2026-09-24    Venkata Ramana          * CHANGE: e-mail and mobile duplicate
--                                         checks are separate; any hit -> 409.
--                                       * Removed "existing user -> re-issue OTP".
-- 2026-09-25    Venkata Ramana          * CHANGE: reference-data failures return
--                                         404; 400 reserved for bad input.
--                                       * BUG FIX: @user_role (BIGINT) no longer
--                                         compared / trimmed as a string.
--                                       * Added @user_role existence check.
--                                       * Added "registrationToken" to payload.
-- 2026-09-29    Venkata Ramana          * FEATURE: ownership row insert.
--                                       * BUG FIX (race condition): ownership
--                                         re-checked inside the transaction
--                                         with UPDLOCK / HOLDLOCK.
--                                       * BUG FIX: CATCH no longer leaks
--                                         ERROR_MESSAGE(); generic 500 message.
--                                       * BUG FIX: rollback uses XACT_STATE().
--                                       * BUG FIX: OTPs kept as zero-padded
--                                         6-character strings.
--                                       * SECURITY: registration token generated
--                                         with CRYPT_GEN_RANDOM.
--                                       * VALIDATION: mobile number digits only.
-- 2026-10-01    Venkata Ramana          * BUG FIX: user_role_id in
--                                         NIV_User_Role_Details now uses the id
--                                         of the Niv_User_Roles row, not the
--                                         user id.
--                                       * BUG FIX: category check used
--                                         "= 0 AND IS NULL" (never true); inputs
--                                         are now NULL-normalised, category is
--                                         optional (DEFAULT NULL) and an unused
--                                         category is stored as NULL.
--                                       * BUG FIX (Msg 156): TRY block guard and
--                                         BEGIN TRAN / COMMIT TRAN balanced.
--                                       * RESPONSE: industry-standard envelope
--                                         (success, statusCode, message, data,
--                                         errors[], timestamp).
-- 2026-10-01    Venkata Ramana          * BUG FIX: owner-unit check is now guarded
--   (rev 2)                               by "@StatusCode IS NULL", applies to
--                                         owner registrations only, and is
--                                         repeated under UPDLOCK / HOLDLOCK
--                                         inside the transaction (THROW 50409).
--                                       * BUG FIX: error field is 'unitnumber'.
--                                       * BUG FIX: statusCode defaults to 500.
--                                       * RESPONSE: errors[] carry a "code".
-- 2026-10-06    Venkata Ramana          * BUG FIX (Invalid column name
--   (rev 3)                               'ownership_type'): Niv_Units_Ownership
--                                         has no such column. Removed it from
--                                         the INSERT, and removed the
--                                         @OWNERSHIP_FLAT_OWN / @ownership_type
--                                         variables and lookups. NO SCHEMA CHANGE.
--                                       * CHANGE: "unit already has an owner" is
--                                         now detected from Niv_Residents
--                                         (resident_type = owner role, is_active
--                                         'A' or 'P', not moved out), both in the
--                                         fast-fail check and in the locked
--                                         re-check inside the transaction.
-- 2026-10-06    Venkata Ramana          * BUG FIX (varchar -> bigint conversion):
--   (rev 4)                               @country / @state are VARCHAR but the
--                                         country / province columns are BIGINT.
--                                         Both are now TRY_CAST to BIGINT
--                                         (400 if non-numeric) and the numeric
--                                         variables are used in the checks.
--                                       * resident_type is VARCHAR; the owner
--                                         checks now compare it as text.
-- 2026-10-14    Venkata Ramana          * CHANGE: Niv_Residents INSERT now also
--   (rev 5)                               stores towerid and floorid (taken from
--                                         @towerid / @floorid, which are already
--                                         validated against Niv_Towers and
--                                         Niv_Floors), so a resident's tower and
--                                         floor no longer have to be derived by
--                                         joining through the unit.
--                                       * SCHEMA: Niv_Residents has new columns
--                                         towerid and floorid (BIGINT).
-- -----------------------------------------------------------------------------
-- NOTES (not changed - need schema / business confirmation from the DB owner):
--   1) Niv_Country_List is validated on country_code and Niv_Province_List on
--      country_id (both BIGINT, compared with the same @country value) -
--      confirm the two columns hold the same value.
--   2) @unit_branch is validated but there is no column to persist it in.
--   3) OTP values are stored via ENCRYPTBYPASSPHRASE (reversible); a one-way
--      HASHBYTES() comparison is normally preferable. The passphrase 'KTS' is
--      hard-coded; move it to a secure store.
--   4) The duplicate checks and the INSERTs are not atomic for e-mail / mobile.
--      A unique index (on a hash of the values) is the real safeguard.
--      DECRYPTBYPASSPHRASE comparisons also force a full table scan.
--   5) The Niv_Units check does not confirm that the unit belongs to
--      @towerid / @floorid / @socid - only that an active unit exists.
--   6) is_primary = 'A' was kept as is; confirm 'A' is the intended flag value.
--   7) Log ERROR_NUMBER() / ERROR_MESSAGE() / ERROR_LINE() to an error-log table
--      in the CATCH block, since the message is no longer returned.
--   8) Assumes Niv_User_Roles has an IDENTITY primary key and that
--      NIV_User_Role_Details.Category_id allows NULL (else store 0).
--   9) Sub roles 1, 2 and 3 are hard-coded as "category required"; consider a
--      flag column on NIV_Sub_Roles instead.
--  10) The owner-unit check treats Niv_Residents rows with is_active 'A' or 'P'
--      as holding the unit. 'P' (pending) means an unverified registration
--      blocks the unit until it is activated or deactivated; use 'A' only if
--      pending owners should not block. Confirm the status values used by
--      Niv_Residents.is_active.
--  11) Niv_Residents.move_out_date is stored as 1900-01-01 (CAST(0 AS DATETIME))
--      for "not moved out"; the check treats NULL, 1900-01-01 and future dates
--      as still resident.
--  12) Niv_Users.user_id is populated with UPPER(@fname), which is not unique.
--  13) Tenants also receive a Niv_Units_Ownership row. This mirrors the
--      existing behaviour; confirm it is intended.
--  14) The HOLDLOCK range lock on Niv_Residents works best with an index on
--      (unit_id, resident_type); without it the lock may cover a table scan.
--  15) Existing Niv_Residents rows created before rev 5 have NULL / 0 in
--      towerid and floorid. Consider a one-time backfill (via Niv_Units ->
--      floor -> tower) so reports and filters on these columns are complete.
--  16) The owner-unit check still keys on unit_id + resident_type. towerid /
--      floorid are informational only and are not part of that check.
-- =============================================================================
CREATE PROCEDURE [dbo].[USP_User_Registration]
    @fname          VARCHAR(250),
    @mobilenumber   VARCHAR(100),
    @mob_cont_code  VARCHAR(20),
    @email          VARCHAR(150),
    @country        VARCHAR(100),
    @state          VARCHAR(100),
    @city           VARCHAR(100),
    @socid          BIGINT,
    @towerid        BIGINT,
    @floorid        BIGINT,
    @unitnumber     BIGINT,
    @user_role      BIGINT,
    @unit_branch    VARCHAR(100),
    @ipaddress      VARCHAR(MAX),
    @user_agent     VARCHAR(MAX),
    @sub_role       BIGINT,
    @sub_role_cat   BIGINT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;      -- any run-time error automatically dooms/rolls back the transaction
    ------------------------------------------------------------------------
    -- Constants
    ------------------------------------------------------------------------
    DECLARE @ROLE_OWNER          BIGINT      = 6;        -- role id of an owner
    DECLARE @ROLE_TENANT         BIGINT      = 7;        -- role id of a tenant
    ------------------------------------------------------------------------
    -- Response / control variables
    ------------------------------------------------------------------------
    DECLARE @StatusCode      INT           = NULL;       -- standard HTTP status code
    DECLARE @Message         VARCHAR(500)  = NULL;       -- human-readable message
    DECLARE @ErrorField      VARCHAR(100)  = NULL;       -- offending input (errors[])
    DECLARE @ErrorCode       VARCHAR(50)   = NULL;       -- machine-readable error code
    DECLARE @DataJson        NVARCHAR(MAX) = NULL;
    DECLARE @ErrorsJson      NVARCHAR(MAX) = N'[]';
    DECLARE @ResponseJson    NVARCHAR(MAX) = NULL;
    ------------------------------------------------------------------------
    -- Working variables
    ------------------------------------------------------------------------
    DECLARE @country_id      BIGINT        = NULL;       -- numeric form of @country
    DECLARE @state_id        BIGINT        = NULL;       -- numeric form of @state
    DECLARE @mob_min_length  INT           = NULL;
    DECLARE @mob_max_length  INT           = NULL;
    DECLARE @uid_by_email    BIGINT        = 0;
    DECLARE @uid_by_mobile   BIGINT        = 0;
    DECLARE @uid             BIGINT        = 0;
    DECLARE @resident_id     BIGINT        = 0;
    DECLARE @user_role_id    BIGINT        = 0;
    DECLARE @role_name       VARCHAR(250)  = NULL;
    DECLARE @passphrase      VARCHAR(10)   = 'KTS';
    DECLARE @email_otp       VARCHAR(10)   = NULL;
    DECLARE @mob_otp         VARCHAR(10)   = NULL;
    DECLARE @token           VARCHAR(MAX)  = NULL;
    ------------------------------------------------------------------------
    -- Normalise inputs: trim strings, replace NULL with an empty / zero value
    -- so that every later check can use a simple comparison.
    ------------------------------------------------------------------------
    SET @fname         = LTRIM(RTRIM(ISNULL(@fname, '')));
    SET @mobilenumber  = LTRIM(RTRIM(ISNULL(@mobilenumber, '')));
    SET @mob_cont_code = LTRIM(RTRIM(ISNULL(@mob_cont_code, '')));
    SET @email         = LTRIM(RTRIM(ISNULL(@email, '')));
    SET @country       = LTRIM(RTRIM(ISNULL(@country, '')));
    SET @state         = LTRIM(RTRIM(ISNULL(@state, '')));
    SET @city          = LTRIM(RTRIM(ISNULL(@city, '')));
    SET @unit_branch   = LTRIM(RTRIM(ISNULL(@unit_branch, '')));
    SET @ipaddress     = LTRIM(RTRIM(ISNULL(@ipaddress, '')));
    SET @user_agent    = LTRIM(RTRIM(ISNULL(@user_agent, '')));
    SET @socid         = ISNULL(@socid, 0);
    SET @towerid       = ISNULL(@towerid, 0);
    SET @floorid       = ISNULL(@floorid, 0);
    SET @unitnumber    = ISNULL(@unitnumber, 0);
    SET @user_role     = ISNULL(@user_role, 0);
    SET @sub_role      = ISNULL(@sub_role, 0);
    SET @sub_role_cat  = ISNULL(@sub_role_cat, 0);
    ------------------------------------------------------------------------
    -- Mandatory-field validation (400 Bad Request)
    -- Every check is guarded by "@StatusCode IS NULL" so that once the first
    -- failure is recorded, every later check (and all DML) is skipped.
    ------------------------------------------------------------------------
    IF @StatusCode IS NULL AND @fname = ''
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'fname';
        SET @Message    = 'Provide the name of the user';
    END
    IF @StatusCode IS NULL AND @mob_cont_code = ''
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'mob_cont_code';
        SET @Message    = 'Provide the country code of the user';
    END
    IF @StatusCode IS NULL AND @mobilenumber = ''
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'mobilenumber';
        SET @Message    = 'Provide the mobile number of the user';
    END
    IF @StatusCode IS NULL AND @email = ''
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'email';
        SET @Message    = 'Provide the email address of the user';
    END
    IF @StatusCode IS NULL AND @country = ''
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'country';
        SET @Message    = 'Enter the country details';
    END
    IF @StatusCode IS NULL AND @state = ''
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'state';
        SET @Message    = 'Enter the state details';
    END
    IF @StatusCode IS NULL AND @city = ''
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'city';
        SET @Message    = 'Enter the city details';
    END
    IF @StatusCode IS NULL AND @socid = 0
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'socid';
        SET @Message    = 'Enter the society details';
    END
    IF @StatusCode IS NULL AND @towerid = 0
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'towerid';
        SET @Message    = 'Enter the tower details';
    END
    IF @StatusCode IS NULL AND @floorid = 0
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'floorid';
        SET @Message    = 'Enter the floor details';
    END
    IF @StatusCode IS NULL AND @unitnumber = 0
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'unitnumber';
        SET @Message    = 'Enter the unit details';
    END
    IF @StatusCode IS NULL AND @user_role = 0
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'user_role';
        SET @Message    = 'Select the user role';
    END
    IF @StatusCode IS NULL AND @unit_branch = ''
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'unit_branch';
        SET @Message    = 'Enter the branch of the unit';
    END
    IF @StatusCode IS NULL AND @ipaddress = ''
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'ipaddress';
        SET @Message    = 'Process declined';
    END
    IF @StatusCode IS NULL AND @user_agent = ''
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'user_agent';
        SET @Message    = 'Process declined';
    END
    -- Only owner (6) and tenant (7) can self-register.
    IF @StatusCode IS NULL AND @user_role NOT IN (@ROLE_OWNER, @ROLE_TENANT)
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'user_role';
        SET @Message    = 'Please select the role as either owner or tenant';
    END
    IF @StatusCode IS NULL AND @sub_role = 0
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'sub_role';
        SET @Message    = 'Please select your sub role';
    END
    -- Sub roles 1, 2 and 3 require a category.
    IF @StatusCode IS NULL AND @sub_role IN (1, 2, 3) AND @sub_role_cat = 0
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'sub_role_cat';
        SET @Message    = 'Please select your role category';
    END
    ------------------------------------------------------------------------
    -- Mobile number validation (400 Bad Request)
    -- Digits only, and length within the range allowed for the country code.
    ------------------------------------------------------------------------
    IF @StatusCode IS NULL AND @mobilenumber LIKE '%[^0-9]%'
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'mobilenumber';
        SET @Message    = 'Mobile number must contain digits only';
    END
    IF @StatusCode IS NULL
    BEGIN
        SELECT
            @mob_min_length = MobileMinLength,
            @mob_max_length = MobileMaxLength
        FROM Niv_Country_List WITH (NOLOCK)
        WHERE country_calling_code = @mob_cont_code
          AND status               = 'A';
        IF @mob_min_length IS NULL OR @mob_max_length IS NULL
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'mob_cont_code';
            SET @Message    = 'Invalid mobile country code';
        END
        ELSE IF LEN(@mobilenumber) NOT BETWEEN @mob_min_length AND @mob_max_length
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'mobilenumber';
            SET @Message    = 'Invalid mobile number length';
        END
    END
    ------------------------------------------------------------------------
    -- Email format validation (400 Bad Request)
    ------------------------------------------------------------------------
    IF @StatusCode IS NULL AND (
           LEN(@email) > 254
        OR @email NOT LIKE '%_@_%._%'
        OR @email LIKE '% %'
        OR @email LIKE '%@%@%'
        OR @email LIKE '%..%'
        OR LEFT(@email, 1)  = '.'
        OR RIGHT(@email, 1) = '.'
        OR CHARINDEX('@.', @email) > 0
        OR CHARINDEX('.@', @email) > 0
    )
    BEGIN
        SET @StatusCode = 400;
        SET @ErrorField = 'email';
        SET @Message    = 'Please enter a valid email address';
    END
    ------------------------------------------------------------------------
    -- Country / state must be numeric ids (400 Bad Request)
    -- Niv_Country_List.country_code and Niv_Province_List.country_id /
    -- province_id are BIGINT, so a non-numeric value would otherwise raise
    -- "Error converting data type varchar to bigint".
    ------------------------------------------------------------------------
    IF @StatusCode IS NULL
    BEGIN
        SET @country_id = TRY_CAST(@country AS BIGINT);
        SET @state_id   = TRY_CAST(@state   AS BIGINT);
        IF @country_id IS NULL
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'country';
            SET @Message    = 'Country must be a numeric value';
        END
        ELSE IF @state_id IS NULL
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'state';
            SET @Message    = 'State must be a numeric value';
        END
    END
    ------------------------------------------------------------------------
    -- Geography / hierarchy / role validation
    -- 404 Not Found - the referenced entity does not exist or is not active
    ------------------------------------------------------------------------
    IF @StatusCode IS NULL AND NOT EXISTS (
        SELECT 1
        FROM Niv_Country_List WITH (NOLOCK)
        WHERE country_code = @country_id
          AND status       = 'A'
    )
    BEGIN
        SET @StatusCode = 404;
        SET @ErrorField = 'country';
        SET @Message    = 'Invalid country';
    END
    -- NOTE 1: country_code (Niv_Country_List) is compared with country_id
    -- (Niv_Province_List); both BIGINT - confirm they hold the same value.
    IF @StatusCode IS NULL AND NOT EXISTS (
        SELECT 1
        FROM Niv_Province_List WITH (NOLOCK)
        WHERE country_id  = @country_id
          AND province_id = @state_id
          AND status      = 'A'
    )
    BEGIN
        SET @StatusCode = 404;
        SET @ErrorField = 'state';
        SET @Message    = 'Invalid state';
    END
    IF @StatusCode IS NULL AND NOT EXISTS (
        SELECT 1
        FROM Niv_Society_Registrations WITH (NOLOCK)
        WHERE soc_id   = @socid
          AND isactive = 'A'
    )
    BEGIN
        SET @StatusCode = 404;
        SET @ErrorField = 'socid';
        SET @Message    = 'Selected society is not in active state';
    END
    IF @StatusCode IS NULL AND NOT EXISTS (
        SELECT 1
        FROM Niv_Towers WITH (NOLOCK)
        WHERE tower_id = @towerid
          AND soc_id   = @socid
          AND isactive = 'A'
    )
    BEGIN
        SET @StatusCode = 404;
        SET @ErrorField = 'towerid';
        SET @Message    = 'Invalid tower details';
    END
    IF @StatusCode IS NULL AND NOT EXISTS (
        SELECT 1
        FROM Niv_Floors WITH (NOLOCK)
        WHERE floor_id = @floorid
          AND tower_id = @towerid
          AND soc_id   = @socid
          AND isactive = 'A'
    )
    BEGIN
        SET @StatusCode = 404;
        SET @ErrorField = 'floorid';
        SET @Message    = 'Invalid floor details';
    END
    -- NOTE 5: unit is not verified against tower / floor / society.
    IF @StatusCode IS NULL AND NOT EXISTS (
        SELECT 1
        FROM Niv_Units WITH (NOLOCK)
        WHERE units_id = @unitnumber
          AND status   = 'A'
    )
    BEGIN
        SET @StatusCode = 404;
        SET @ErrorField = 'unitnumber';
        SET @Message    = 'Invalid unit details';
    END
    -- Role must exist and be active; its name is stored as the user type.
    IF @StatusCode IS NULL
    BEGIN
        SELECT @role_name = name
        FROM Niv_Roles WITH (NOLOCK)
        WHERE role_id  = @user_role
          AND isactive = 'A';
        IF @role_name IS NULL
        BEGIN
            SET @StatusCode = 404;
            SET @ErrorField = 'user_role';
            SET @Message    = 'Invalid user role';
        END
    END
    -- Sub role must exist, be active and belong to the selected role.
    IF @StatusCode IS NULL AND NOT EXISTS (
        SELECT 1
        FROM NIV_Sub_Roles WITH (NOLOCK)
        WHERE isactive    = 'A'
          AND role_id     = @user_role
          AND sub_role_id = @sub_role
    )
    BEGIN
        SET @StatusCode = 404;
        SET @ErrorField = 'sub_role';
        SET @Message    = 'Invalid user sub role';
    END
    -- Category is validated only when one is supplied (or required - see the
    -- 400 check above), so sub roles without categories are not rejected.
    IF @StatusCode IS NULL AND @sub_role_cat <> 0 AND NOT EXISTS (
        SELECT 1
        FROM NIV_Sub_Role_Categories WITH (NOLOCK)
        WHERE isactive    = 'A'
          AND sub_role_id = @sub_role
          AND category_id = @sub_role_cat
    )
    BEGIN
        SET @StatusCode = 404;
        SET @ErrorField = 'sub_role_cat';
        SET @Message    = 'Invalid user sub role category';
    END
    ------------------------------------------------------------------------
    -- Duplicate-account detection (409 Conflict)
    -- Email and mobile are checked SEPARATELY. If either one (or both) is
    -- already attached to a user, nothing is inserted.
    ------------------------------------------------------------------------
    IF @StatusCode IS NULL
    BEGIN
        -- 1) Is the email already attached to a user?
        SELECT TOP (1) @uid_by_email = id
        FROM Niv_Users WITH (NOLOCK)
        WHERE CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@passphrase, email)) = @email;
        -- 2) Is the mobile number (with its country code) already attached to a user?
        SELECT TOP (1) @uid_by_mobile = id
        FROM Niv_Users WITH (NOLOCK)
        WHERE CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@passphrase, mobile_number)) = @mobilenumber
          AND mobile_Country_Code = @mob_cont_code;
        SET @uid_by_email  = ISNULL(@uid_by_email, 0);
        SET @uid_by_mobile = ISNULL(@uid_by_mobile, 0);
        IF @uid_by_email <> 0 AND @uid_by_mobile <> 0
        BEGIN
            SET @StatusCode = 409;
            SET @ErrorField = 'email, mobilenumber';
            SET @Message    = 'Email address and mobile number are already registered with an existing user';
        END
        ELSE IF @uid_by_email <> 0
        BEGIN
            SET @StatusCode = 409;
            SET @ErrorField = 'email';
            SET @Message    = 'Email address is already registered with an existing user';
        END
        ELSE IF @uid_by_mobile <> 0
        BEGIN
            SET @StatusCode = 409;
            SET @ErrorField = 'mobilenumber';
            SET @Message    = 'Mobile number is already registered with an existing user';
        END
    END
    ------------------------------------------------------------------------
    -- Owner availability (owner registrations only) - 409 Conflict
    -- Niv_Units_Ownership has no ownership-type column, so an existing owner
    -- is detected through Niv_Residents (resident_type = owner role).
    -- 'A' = active, 'P' = pending verification (both hold the unit).
    -- A resident who has moved out no longer holds the unit.
    -- Fast-fail check; repeated under lock inside the transaction below.
    -- Tenants are NOT blocked: a unit with an owner can have tenants.
    ------------------------------------------------------------------------
    IF @StatusCode IS NULL
       AND @user_role = @ROLE_OWNER
       AND EXISTS (
            SELECT 1
            FROM Niv_Residents WITH (NOLOCK)
            WHERE unit_id       = @unitnumber
              AND resident_type = CONVERT(VARCHAR(20), @ROLE_OWNER)
              AND is_active IN ('A', 'P')
              AND (   move_out_date IS NULL
                   OR move_out_date <= CAST(0 AS DATETIME)
                   OR move_out_date >  GETDATE())
       )
    BEGIN
        SET @StatusCode = 409;
        SET @ErrorField = 'unitnumber';
        SET @Message    = 'Unit is already registered to another user as flat owner';
    END
    ------------------------------------------------------------------------
    -- Main transactional block: brand-new registration + OTP issue for both
    -- channels. Only reached when every validation above passed.
    ------------------------------------------------------------------------
    BEGIN TRY
        IF @StatusCode IS NULL
        BEGIN
            BEGIN TRAN;
            ------------------------------------------------------------------
            -- Re-check the owner under lock so that two concurrent owner
            -- registrations for the same unit cannot both succeed.
            -- THROW jumps to the CATCH block, which rolls back and maps
            -- error 50409 to a 409 response.
            ------------------------------------------------------------------
            IF @user_role = @ROLE_OWNER
               AND EXISTS (
                    SELECT 1
                    FROM Niv_Residents WITH (UPDLOCK, HOLDLOCK)
                    WHERE unit_id       = @unitnumber
                      AND resident_type = CONVERT(VARCHAR(20), @ROLE_OWNER)
                      AND is_active IN ('A', 'P')
                      AND (   move_out_date IS NULL
                           OR move_out_date <= CAST(0 AS DATETIME)
                           OR move_out_date >  GETDATE())
               )
            BEGIN
                THROW 50409, 'Unit is already registered to another user as flat owner', 1;
            END
            ------------------------------------------------------------------
            -- User (status 'P' = pending until e-mail / mobile are verified)
            ------------------------------------------------------------------
            INSERT INTO Niv_Users WITH (ROWLOCK)
            (
                user_id, name, profile_pic_url, user_type, isactive,
                email_verified, mobile_verified,
                created_on, updated_on, last_login_at,
                email, mobile_number, Password_hash,
                soc_id, mobile_Country_Code
            )
            VALUES
            (
                UPPER(@fname), @fname, 'N.A.', @role_name, 'P',
                'N', 'N',
                GETDATE(), CAST(0 AS DATETIME), CAST(0 AS DATETIME),
                ENCRYPTBYPASSPHRASE(@passphrase, @email),
                ENCRYPTBYPASSPHRASE(@passphrase, @mobilenumber),
                ENCRYPTBYPASSPHRASE(@passphrase, 'N.A.'),
                @socid, @mob_cont_code
            );
            SET @uid = CAST(SCOPE_IDENTITY() AS BIGINT);
            ------------------------------------------------------------------
            -- Resident (the user is its own primary contact)
            ------------------------------------------------------------------
            INSERT INTO Niv_Residents WITH (ROWLOCK)
            (
                user_id, soc_id, unit_id, resident_type, relationship,
                mobile_number, email, primary_contact_id,
                move_in_date, move_out_date, is_active, towerid, floorid
            )
            VALUES
            (
                @uid, @socid, @unitnumber, @user_role, 'SELF',
                ENCRYPTBYPASSPHRASE(@passphrase, @mobilenumber),
                ENCRYPTBYPASSPHRASE(@passphrase, @email),
                @uid,
                GETDATE(), CAST(0 AS DATETIME), 'P', @towerid, @floorid
            );
            SET @resident_id = CAST(SCOPE_IDENTITY() AS BIGINT);
            ------------------------------------------------------------------
            -- Unit ownership link (unit <-> resident).
            -- The table has no ownership-type column; owner vs tenant is held
            -- in Niv_Residents.resident_type, and the sub role / category in
            -- NIV_User_Role_Details.
            ------------------------------------------------------------------
            INSERT INTO Niv_Units_Ownership WITH (ROWLOCK)
            (
                unit_id, resident_id, start_date, end_date, is_primary
            )
            VALUES
            (
                @unitnumber, @resident_id, GETDATE(), CAST(0 AS DATETIME), 'A'
            );
            ------------------------------------------------------------------
            -- User role
            ------------------------------------------------------------------
            INSERT INTO Niv_User_Roles WITH (ROWLOCK)
            (
                user_id, role_id, society_id, assigned_at, updated_on, isactive
            )
            VALUES
            (
                @uid, @user_role, @socid, GETDATE(), CAST(0 AS DATETIME), 'P'
            );
            SET @user_role_id = CAST(SCOPE_IDENTITY() AS BIGINT);
            ------------------------------------------------------------------
            -- User role details (sub role / category)
            -- user_role_id references the Niv_User_Roles row, NOT the user id.
            -- An unused category is stored as NULL (not 0).
            ------------------------------------------------------------------
            INSERT INTO NIV_User_Role_Details WITH (ROWLOCK)
            (
                user_role_id, sub_role_id, Category_id,
                assigned_on, updated_on, isactive
            )
            VALUES
            (
                @user_role_id, @sub_role, NULLIF(@sub_role_cat, 0),
                GETDATE(), CAST(0 AS DATETIME), 'P'
            );
            ------------------------------------------------------------------
            -- OTPs - a brand-new registration gets one for BOTH channels.
            -- Kept as zero-padded 6-character strings (no lost leading zeros).
            -- Valid for 15 minutes. identifier: E = email, M = mobile.
            ------------------------------------------------------------------
            SET @email_otp = RIGHT('000000' + CONVERT(VARCHAR(10), dbo.UFN_GenerateOtp(6, NEWID())), 6);
            SET @mob_otp   = RIGHT('000000' + CONVERT(VARCHAR(10), dbo.UFN_GenerateOtp(6, NEWID())), 6);
            INSERT INTO Niv_Otp_Verifications WITH (ROWLOCK)
            (
                user_id, identifier, otp_type, is_used, attempts,
                expires_at, created_on, otp_hash, resend_count
            )
            VALUES
            (
                @uid, 'E', 'UR', 0, 0,
                DATEADD(MINUTE, 15, GETDATE()), GETDATE(),
                ENCRYPTBYPASSPHRASE(@passphrase, @email_otp), 0
            ),
            (
                @uid, 'M', 'UR', 0, 0,
                DATEADD(MINUTE, 15, GETDATE()), GETDATE(),
                ENCRYPTBYPASSPHRASE(@passphrase, @mob_otp), 0
            );
            ------------------------------------------------------------------
            -- Registration token (cryptographically random, not guessable)
            -- Valid for 10 days.
            ------------------------------------------------------------------
            SET @token = 'NIV_UR_' + CONVERT(VARCHAR(64), CRYPT_GEN_RANDOM(32), 2);
            INSERT INTO dbo.NIV_User_Registration_Token WITH (ROWLOCK)
            (
                uid, session_token, is_registration_completed, ip_address,
                user_agent, current_step, created_on, updated_on, expires_at, isactive
            )
            VALUES
            (
                @uid, ENCRYPTBYPASSPHRASE(@passphrase, @token), 'N', @ipaddress,
                @user_agent, 'NUR', GETDATE(), CAST(0 AS DATETIME), DATEADD(DAY, 10, GETDATE()), 'A'
            );
            SET @StatusCode = 201;
            SET @Message    = 'User registered successfully - verification OTP(s) issued';
            COMMIT TRAN;
        END
    END TRY
    BEGIN CATCH
        -- Roll back whatever is open (XACT_STATE() is -1 for a doomed tran).
        IF XACT_STATE() <> 0
            ROLLBACK TRAN;
        IF ERROR_NUMBER() = 50409          -- owner conflict raised by the in-transaction re-check
        BEGIN
            SET @StatusCode = 409;
            SET @ErrorField = 'unitnumber';
            SET @Message    = ERROR_MESSAGE();
        END
        ELSE
        BEGIN
            SET @StatusCode = 500;
            SET @ErrorField = NULL;
            SET @Message    = 'An unexpected error occurred while processing the request';
            -- TODO (note 7): log ERROR_NUMBER() / ERROR_MESSAGE() / ERROR_LINE() to an error-log table
        END
        -- Never return secrets from a failed registration.
        SET @email_otp = NULL;
        SET @mob_otp   = NULL;
        SET @token     = NULL;
    END CATCH
    ------------------------------------------------------------------------
    -- Safety net: a status code must always be returned.
    ------------------------------------------------------------------------
    IF @StatusCode IS NULL
    BEGIN
        SET @StatusCode = 500;
        SET @ErrorField = NULL;
        SET @Message    = 'An unexpected error occurred while processing the request';
    END
    ------------------------------------------------------------------------
    -- Build the JSON response
    -- "data"   is populated only for a successful registration (201);
    -- "errors" is an empty array on success and holds the error detail for
    --          every failed response (400 / 404 / 409 / 500).
    ------------------------------------------------------------------------
    IF @StatusCode = 201
    BEGIN
        SET @DataJson = (
            SELECT
                @email                                                           AS email,
                @mobilenumber                                                    AS mobileNumber,
                @mob_cont_code                                                   AS mobileCountryCode,
                @email_otp                                                       AS emailOtp,
                @mob_otp                                                         AS mobileOtp,
                CAST(CASE WHEN @email_otp IS NOT NULL THEN 1 ELSE 0 END AS BIT)  AS emailVerificationRequired,
                CAST(CASE WHEN @mob_otp   IS NOT NULL THEN 1 ELSE 0 END AS BIT)  AS mobileVerificationRequired,
                @token                                                           AS registrationToken
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );
    END
    ELSE
    BEGIN
        -- Machine-readable error code derived from the HTTP status.
        SET @ErrorCode = CASE @StatusCode
                             WHEN 400 THEN 'BAD_REQUEST'
                             WHEN 404 THEN 'NOT_FOUND'
                             WHEN 409 THEN 'CONFLICT'
                             ELSE          'INTERNAL_SERVER_ERROR'
                         END;
        SET @ErrorsJson = (
            SELECT
                @ErrorCode  AS code,
                @ErrorField AS field,
                @Message    AS message
            FOR JSON PATH, INCLUDE_NULL_VALUES
        );
    END
    SET @ResponseJson = (
        SELECT
            CAST(CASE WHEN @StatusCode = 201 THEN 1 ELSE 0 END AS BIT)       AS success,
            @StatusCode                                                      AS statusCode,
            @Message                                                         AS message,
            JSON_QUERY(@DataJson)                                            AS data,
            JSON_QUERY(@ErrorsJson)                                          AS errors,
            CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z'                AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS Response;
END
GO
