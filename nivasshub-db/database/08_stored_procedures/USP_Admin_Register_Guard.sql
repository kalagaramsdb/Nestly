/****** Object:  StoredProcedure [dbo].[USP_Admin_Register_Guard]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  2026-10-22
-- Modified:     Venkata Ramana - 2026-10-23 - v2.0 refactor (see Change log)
-- Modified:     Venkata Ramana - 2026-10-23 - v2.1 guard registration OTP
-- Modified:     2026-10-28 - v2.2 society resolution fix, @socid validation, OTP identifier
-- Modified:     2026-10-28 - v2.3 KYC_doc_id FK fix, country/KYC validation, FK error mapping
-- Modified:     2026-10-28 - v2.4 block guard registration for society id 1
-- Description:  Registers a new security guard (vendor + staff record) on behalf of an
--               authenticated admin, issues a one-day guard KYC registration token and
--               generates a guard registration OTP (usp_generate_otp_guard).
--
--               Processing steps
--                 1. Trim and validate all input parameters.
--                 2. Validate the admin session (fn_ValidateAdminSession).
--                 3. Authorise the admin (role must hold at least one required permission).
--                 4. Resolve and validate the society:
--                      - super admin (@SuperAdminId) : society comes from @socid
--                      - any other admin             : society comes from Niv_Admin_Users
--                    The same @SocietyId is then used for vendor, staff and KYC rows.
--                    Registration is rejected (403) when the resolved society is
--                    @BlockedSocietyId (1).
--                 5. Validate the country code (Niv_Country_List) and the KYC document
--                    type (Niv_KYC_Document_Master).
--                 6. Inside ONE transaction:
--                      a. Serialise concurrent requests for the same mobile number (applock).
--                      b. Reject the request if the guard mobile is already registered.
--                      c. Insert Niv_Vendor, Niv_Staff_Details, KYC document,
--                         NIV_Guard_Registration_Token.
--                      d. Generate the registration OTP (usp_generate_otp_guard).
--                 7. Return a single JSON response envelope.
--
--               Error handling pattern
--                 Every failed check sets @StatusCode, @ErrorField and @Message. Later steps
--                 run only while @StatusCode = 200. Unexpected errors are caught in CATCH
--                 and returned as 500.
--
-- Parameters:
--   @session_token    Admin session token (required)
--   @ipadd            Client IP address (required)
--   @guardname        Guard full name (required)
--   @guardcontcode    Mobile country code WITH the plus sign, e.g. +91 (required).
--                     Must exist in Niv_Country_List.country_calling_code.
--   @guardmobnumber   Guard mobile number, digits only, 6 to 15 digits (required)
--   @contractstart    Contract start date (required)
--   @contractend      Contract end date, must be >= start date (required)
--   @contractstatus   Contract status supplied by the caller (required)
--   @dinfo            Device / user-agent information (required)
--   @documentid       Address proof document type id (required, > 0). Must be an active
--                     guard document in Niv_KYC_Document_Master for the guard's country
--                     ('IN' for +91, 'ALL' otherwise). Stored in document_name_id.
--   @document         Address proof document (required)
--   @socid            Society id. REQUIRED when the caller is the super admin
--                     (@SuperAdminId); IGNORED for every other admin, whose society is
--                     taken from Niv_Admin_Users. Optional, defaults to 0.
--                     Kept LAST so callers written for v2.1 and earlier (positional)
--                     keep working.
--
-- Returns:      RETURN value : HTTP status code (INT)
--               Result set   : one row, two columns
--                                httpStatus  INT            same HTTP status code
--                                response    NVARCHAR(MAX)  JSON document (below)
--
--               Success (HTTP 201)
--               {
--                 "success": true,
--                 "statusCode": 201,
--                 "message": "Success",
--                 "data": {
--                   "employeeCode": "2026-45123456",
--                   "registrationToken": "NIV_GR_...",
--                   "tokenExpiresAt": "2026-10-24T10:15:45.123",
--                   "otp": "123456",              <- only when @ReturnOtpInResponse = 1
--                   "otpExpiresInSeconds": 300
--                 },
--                 "meta": { "timestamp": "2026-10-23T04:45:45.123Z", "referenceId": null }
--               }
--
--               Failure (data is {}, errorField is present only when a field caused the error)
--               {
--                 "success": false,
--                 "statusCode": 400,
--                 "message": "Enter the guard name.",
--                 "errorField": "guard_name",
--                 "data": {},
--                 "meta": { "timestamp": "2026-10-23T04:45:45.123Z", "referenceId": null }
--               }
--
--               meta.referenceId is null except for HTTP 500, where it holds a GUID that
--               identifies the failure in the error log.
--
--               Status codes used
--                 201 Created               Guard registered
--                 400 Bad Request           Missing / malformed input (incl. society not selected,
--                                           unknown country code, invalid KYC document)
--                 401 Unauthorized          Invalid or expired session
--                 403 Forbidden             Admin lacks permission / has no active society /
--                                           action not allowed for the society (id 1)
--                 409 Conflict              Guard already registered / concurrent request / duplicate key
--                 422 Unprocessable Entity  Input is well formed but logically invalid
--                                           (end < start, society not found / inactive,
--                                           foreign key violation)
--                 429 Too Many Requests     OTP rate limit reached (raised by usp_generate_otp_guard)
--                 500 Internal Server Error Unexpected failure (details are never exposed)
--
-- Change log
-- ---------------------------------------------------------------------------------------
-- Date        Author            Version  Description
-- ---------------------------------------------------------------------------------------
-- 2026-10-22  Venkata Ramana    1.0      Initial version.
-- 2026-10-23  Venkata Ramana    2.0      Bug fixes, TRY/CATCH + transaction, JSON envelope,
--                                        HTTP status codes, @contratcstart renamed to
--                                        @contractstart.
-- 2026-10-23  Venkata Ramana    2.1      Calls usp_generate_otp_guard inside the registration
--                                        transaction and returns otp / otpExpiresInSeconds.
--                                        Added HTTP 429 mapping for OTP rate limit (50001).
-- 2026-10-28  Venkata Ramana    2.2      * Society resolution fixed (non-super admins now get
--                                          their society from Niv_Admin_Users), validated after
--                                          authorisation; one @SocietyId for vendor/staff/KYC.
--                                        * @SuperAdminId constant replaces magic number 21.
--                                        * @socid moved to the LAST parameter.
--                                        * OTP identifier = country code + mobile number.
--                                        * @documentid validated (> 0); OTP only echoed when
--                                          @ReturnOtpInResponse = 1.
--                                        NOT CHANGED (by decision): passphrase storage.
-- 2026-10-28  Venkata Ramana    2.3      * DB FIX (outside this proc): KYC_doc_id is the IDENTITY
--                                          column of NIV_Vendor_KYC_Documents, but
--                                          FK_NIV_Vendor_KYC_Documents_Niv_KYC_Document_Master was
--                                          defined on it, so every insert failed. The FK must be
--                                          on document_name_id. The proc does NOT insert KYC_doc_id.
--                                        * Country code check (Niv_Country_List) and KYC document
--                                          check (Niv_KYC_Document_Master) are part of the proc;
--                                          the two KYC branches are merged into one query.
--                                        * Typo fixed in the KYC error message; country code error
--                                          field renamed to 'country_code' (matches section 3).
--                                        * CATCH maps error 547 (FK / constraint) to HTTP 422.
--                                        * Header documents @guardcontcode as '+91' style.
--                                        OPEN ITEMS: @contractstatus -> service_type mapping, SMS delivery
--                                        of the OTP.
-- 2026-10-28  Venkata Ramana    2.4      * Registration blocked (HTTP 403) when the resolved
--                                          society is @BlockedSocietyId (1). Checked on the
--                                          resolved @SocietyId, so it covers both the super
--                                          admin (@socid) and other admins (Niv_Admin_Users).
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Admin_Register_Guard]
    @session_token   VARCHAR(512),
    @ipadd           VARCHAR(500),
    @guardname       VARCHAR(500),
    @guardcontcode   VARCHAR(20),
    @guardmobnumber  VARCHAR(50),
    @contractstart   DATETIME,
    @contractend     DATETIME,
    @contractstatus  VARCHAR(20),
    @dinfo           VARCHAR(500),
    @documentid      BIGINT,
    @document        VARCHAR(MAX),
    @socid           BIGINT = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;      -- Any run-time error dooms the transaction and rolls it back
    /* ------------------------------------------------------------------
       1. Declarations
       ------------------------------------------------------------------ */
    -- Response envelope
    DECLARE @StatusCode        INT            = 200;                -- 200 = "no error so far"
    DECLARE @ErrorField        VARCHAR(100)   = NULL;               -- Field that caused the error
    DECLARE @Message           NVARCHAR(2048) = N'Success';
    DECLARE @ReferenceId       VARCHAR(36)    = NULL;               -- Set for HTTP 500 only
    DECLARE @Data              NVARCHAR(MAX)  = NULL;               -- JSON payload (success only)
    DECLARE @Meta              NVARCHAR(MAX);
    DECLARE @Response          NVARCHAR(MAX);
    -- Configuration
    -- TODO: move the passphrase to secure storage (key vault / certificate / asymmetric key).
    DECLARE @PassPhrase        VARCHAR(100)   = 'KTS';
    DECLARE @EmptyDate         DATETIME       = '1900-01-01';       -- "No date" sentinel used by the tables
    DECLARE @RegistrationStep  VARCHAR(10)    = 'GOTPV';            -- First step of guard registration
    DECLARE @TokenPrefix       VARCHAR(10)    = 'NIV_GR_';
    DECLARE @SuperAdminId      BIGINT         = 21;                 -- Admin allowed to pick any society via @socid
    DECLARE @BlockedSocietyId  BIGINT         = 1;                  -- Society for which guard registration is not allowed
    DECLARE @ReturnOtpInResponse BIT          = 1;                  -- 1 = dev/test only: echo the OTP to the caller
    DECLARE @IndiaCallingCode  VARCHAR(20)    = '+91';
    -- Time stamps (captured once so every column in this call is consistent)
    DECLARE @Now               DATETIME       = GETDATE();
    DECLARE @UtcNow            DATETIME2(6)   = SYSUTCDATETIME();
    -- Session / authorisation
    DECLARE @RoleId            BIGINT         = NULL;
    DECLARE @AdminId           BIGINT         = NULL;
    DECLARE @FnErrorCode       INT            = NULL;
    DECLARE @FnErrorMsg        VARCHAR(500)   = NULL;
    DECLARE @RowCnt            INT            = 0;
    DECLARE @IsSuperAdmin      BIT            = 0;
    -- Business data
    DECLARE @SocietyId         BIGINT         = 0;
    DECLARE @VendorId          BIGINT         = 0;
    DECLARE @ExistingVendorId  BIGINT         = 0;
    DECLARE @ExistingSocietyId BIGINT         = 0;
    DECLARE @SocietyName       VARCHAR(500)   = NULL;
    DECLARE @EmployeeCode      VARCHAR(50)    = NULL;
    DECLARE @Attempt           INT            = 0;
    DECLARE @Token             VARCHAR(256);
    DECLARE @ExpiresAt         DATETIME;
    DECLARE @KycCountryCode    VARCHAR(10)    = NULL;               -- Country scope used in Niv_KYC_Document_Master
    -- OTP
    DECLARE @Otp               VARCHAR(10)    = NULL;
    DECLARE @OtpTtlSec         INT            = 300;                -- OTP valid for 5 minutes
    DECLARE @OtpType           VARCHAR(50)    = 'GUARD_REG';
    DECLARE @OtpIdentifier     VARCHAR(500)   = NULL;
    -- Error handling helpers
    DECLARE @LockKey           NVARCHAR(255);
    DECLARE @LockResult        INT;
    DECLARE @ErrNumber         INT;
    BEGIN TRY
        /* ------------------------------------------------------------------
           2. Normalise input (trim, replace NULL with empty string)
           ------------------------------------------------------------------ */
        SET @session_token  = LTRIM(RTRIM(ISNULL(@session_token,  '')));
        SET @ipadd          = LTRIM(RTRIM(ISNULL(@ipadd,          '')));
        SET @guardname      = LTRIM(RTRIM(ISNULL(@guardname,      '')));
        SET @guardcontcode  = LTRIM(RTRIM(ISNULL(@guardcontcode,  '')));
        SET @guardmobnumber = LTRIM(RTRIM(ISNULL(@guardmobnumber, '')));
        SET @contractstatus = LTRIM(RTRIM(ISNULL(@contractstatus, '')));
        SET @dinfo          = LTRIM(RTRIM(ISNULL(@dinfo,          '')));
        SET @document       = LTRIM(RTRIM(ISNULL(@document,       '')));
        SET @socid          = ISNULL(@socid, 0);
        /* ------------------------------------------------------------------
           3. Validate input (first failing rule wins)
           ------------------------------------------------------------------ */
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'session_token';
            SET @Message    = N'Session token is required.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'ip_address';
            SET @Message    = N'IP address is required.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'device_info';
            SET @Message    = N'Device information is required.';
        END
        ELSE IF @guardname = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'guard_name';
            SET @Message    = N'Enter the guard name.';
        END
        ELSE IF @guardcontcode = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'country_code';
            SET @Message    = N'Enter the mobile country code.';
        END
        ELSE IF @guardmobnumber = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'mobile_number';
            SET @Message    = N'Enter the guard mobile number.';
        END
        ELSE IF @guardmobnumber LIKE '%[^0-9]%' OR LEN(@guardmobnumber) NOT BETWEEN 6 AND 15
        BEGIN
            -- Digits only, 6 to 15 digits (E.164 maximum is 15)
            SET @StatusCode = 400;
            SET @ErrorField = 'mobile_number';
            SET @Message    = N'Guard mobile number must contain 6 to 15 digits only.';
        END
        ELSE IF @contractstart IS NULL OR @contractstart = @EmptyDate
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'contract_start';
            SET @Message    = N'Enter the contract start date.';
        END
        ELSE IF @contractend IS NULL OR @contractend = @EmptyDate
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'contract_end';
            SET @Message    = N'Enter the contract end date.';
        END
        ELSE IF @contractstatus = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'contract_status';
            SET @Message    = N'Enter the contract status.';
        END
        ELSE IF @contractend < @contractstart
        BEGIN
            SET @StatusCode = 422;
            SET @ErrorField = 'contract_end';
            SET @Message    = N'Contract end date cannot be earlier than the start date.';
        END
        ELSE IF @documentid IS NULL OR @documentid <= 0
        BEGIN
            -- Checked before @document so the caller is told which proof type is missing first.
            -- The id is validated against Niv_KYC_Document_Master in section 5c.
            SET @StatusCode = 400;
            SET @ErrorField = 'documentid';
            SET @Message    = N'Provide the address proof you are uploading.';
        END
        ELSE IF @document = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'document';
            SET @Message    = N'Upload the address proof.';
        END
        /* ------------------------------------------------------------------
           4. Validate the admin session
              @Now is passed in because GETDATE() is not allowed inside the function.
           ------------------------------------------------------------------ */
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @RoleId      = v.RoleId,
                   @AdminId     = v.AdminUserId,
                   @FnErrorCode = v.ErrorCode,
                   @FnErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @Now) AS v;
            SET @RowCnt = @@ROWCOUNT;   -- Must be read immediately after the SELECT
            IF @RowCnt = 0 OR @FnErrorCode IS NULL
            BEGIN
                -- Function returned nothing: treat as an invalid session
                SET @StatusCode = 401;
                SET @ErrorField = 'session_token';
                SET @Message    = N'Invalid or expired session.';
            END
            ELSE IF @FnErrorCode <> 200
            BEGIN
                -- Pass the function's verdict through when it is a valid 4xx code, else use 401
                SET @StatusCode = CASE WHEN @FnErrorCode BETWEEN 400 AND 499 THEN @FnErrorCode ELSE 401 END;
                SET @ErrorField = 'session_token';
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
            END
        END
        /* ------------------------------------------------------------------
           5. Authorise: the admin's role needs at least ONE of the required permissions
              (3, 23, 43, 63). No NOLOCK - authorisation must read committed data.
           ------------------------------------------------------------------ */
        IF @StatusCode = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Role_Permissions AS rp
                           WHERE  rp.role_id       = @RoleId
                             AND  rp.permission_id IN (3, 23, 43, 63))
        BEGIN
            SET @StatusCode = 403;
            SET @Message    = N'You are not allowed to perform this operation.';
        END
        /* ------------------------------------------------------------------
           5b. Resolve and validate the society (after authorisation, so callers who
               are not allowed cannot probe society ids).
               super admin -> @socid ; everyone else -> society mapped to the admin.
           ------------------------------------------------------------------ */
        IF @StatusCode = 200
        BEGIN
            SET @IsSuperAdmin = CASE WHEN @AdminId = @SuperAdminId THEN 1 ELSE 0 END;
            IF @IsSuperAdmin = 1
            BEGIN
                IF @socid <= 0
                BEGIN
                    SET @StatusCode = 400;
                    SET @ErrorField = 'socid';
                    SET @Message    = N'Select society.';
                END
                ELSE
                    SET @SocietyId = @socid;
            END
            ELSE
            BEGIN
                SELECT TOP (1) @SocietyId = ISNULL(a.society_id, 0)
                FROM   dbo.Niv_Admin_Users AS a
                WHERE  a.admin_user_id = @AdminId
                  AND  a.is_active     = 'A';
                IF @SocietyId = 0
                BEGIN
                    SET @StatusCode = 403;
                    SET @Message    = N'No active society is linked to your account.';
                END
            END
            -- Guard registration is not allowed for the blocked society (applies to both paths)
            IF @StatusCode = 200 AND @SocietyId = @BlockedSocietyId
            BEGIN
                SET @StatusCode = 403;
                SET @ErrorField = CASE WHEN @IsSuperAdmin = 1 THEN 'socid' ELSE NULL END;
                SET @Message    = N'This action is not allowed for this society.';
            END
            -- The society must exist and be active (applies to both paths)
            IF @StatusCode = 200
               AND NOT EXISTS (SELECT 1
                               FROM   dbo.Niv_Society_Registrations AS s
                               WHERE  s.soc_id   = @SocietyId
                                 AND  s.isactive = 'A')
            BEGIN
                SET @StatusCode = 422;
                SET @ErrorField = CASE WHEN @IsSuperAdmin = 1 THEN 'socid' ELSE NULL END;
                SET @Message    = N'The society is not valid or is not active.';
            END
        END
        /* ------------------------------------------------------------------
           5c. Country code and KYC document type
               - the country calling code must exist and be active (format '+91')
               - the document must be an active guard document for the guard's country:
                 'IN' for +91, 'ALL' for every other country.
               These checks match the FK: NIV_Vendor_KYC_Documents.document_name_id ->
               Niv_KYC_Document_Master.document_name_id.
           ------------------------------------------------------------------ */
        IF @StatusCode = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Country_List AS c
                           WHERE  c.country_calling_code = @guardcontcode
                             AND  c.status               = 'A')
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'country_code';
            SET @Message    = N'Invalid country code. It should look like ''+91''.';
        END
        IF @StatusCode = 200
        BEGIN
            SET @KycCountryCode = CASE WHEN @guardcontcode = @IndiaCallingCode THEN 'IN' ELSE 'ALL' END;
            IF NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_KYC_Document_Master AS m
                           WHERE  m.document_name_id = @documentid
                             AND  m.user_type        = 'G'
                             AND  m.kyc_for          = 'G'
                             AND  m.is_active        = 'A'
                             AND  m.country_code     = @KycCountryCode)
            BEGIN
                SET @StatusCode = 400;
                SET @ErrorField = 'documentid';
                SET @Message    = N'This KYC document is not a valid listed document.';
            END
        END
        /* ------------------------------------------------------------------
           6. Registration (single atomic transaction)
              Any failure inside sets @StatusCode and the whole transaction is rolled back.
           ------------------------------------------------------------------ */
        IF @StatusCode = 200
        BEGIN
            BEGIN TRANSACTION;
            -- 6a. Serialise concurrent requests for the same mobile number so the
            --     duplicate check and the insert cannot interleave. The lock is released
            --     automatically on COMMIT / ROLLBACK.
            SET @LockKey = N'GuardReg:' + @guardcontcode + N':' + @guardmobnumber;
            EXEC @LockResult = sys.sp_getapplock
                 @Resource    = @LockKey,
                 @LockMode    = 'Exclusive',
                 @LockOwner   = 'Transaction',
                 @LockTimeout = 5000;
            IF @LockResult < 0
            BEGIN
                SET @StatusCode = 409;
                SET @ErrorField = 'mobile_number';
                SET @Message    = N'Another registration for this mobile number is in progress. Please retry.';
            END
            -- 6b. Duplicate check (active or pending guards with the same mobile)
            --     NOTE: phone is encrypted, so the comparison decrypts each row. Consider a
            --     deterministic hash column (e.g. SHA2_256 of country code + number) with an
            --     index for better performance.
            IF @StatusCode = 200
            BEGIN
                SELECT TOP (1)
                       @ExistingVendorId  = v.vendor_id,
                       @ExistingSocietyId = ISNULL(v.society_id, 0)
                FROM   dbo.Niv_Vendor AS v
                WHERE  v.cont_code       = @guardcontcode
                  AND  v.contract_status IN ('A', 'P')
                  AND  CONVERT(VARCHAR(50), DECRYPTBYPASSPHRASE(@PassPhrase, v.phone)) = @guardmobnumber
                ORDER BY v.vendor_id DESC;
                IF @ExistingVendorId <> 0 AND @ExistingSocietyId <> 0
                BEGIN
                    SELECT @SocietyName = CONVERT(VARCHAR(500), DECRYPTBYPASSPHRASE(@PassPhrase, s.society_name))
                    FROM   dbo.Niv_Society_Registrations AS s
                    WHERE  s.soc_id   = @ExistingSocietyId
                      AND  s.isactive = 'A';
                    SET @StatusCode = 409;
                    SET @ErrorField = 'mobile_number';
                    SET @Message    = N'Guard is already working in ' + ISNULL(@SocietyName, N'another society') + N'.';
                END
                ELSE IF @ExistingVendorId <> 0
                BEGIN
                    SET @StatusCode = 409;
                    SET @ErrorField = 'mobile_number';
                    SET @Message    = N'Guard mobile number is already registered.';
                END
            END
            -- 6c. Employee code (time based, so re-check for a clash; bounded retries)
            IF @StatusCode = 200
            BEGIN
                WHILE @Attempt < 5
                BEGIN
                    SET @EmployeeCode = dbo.fn_GenerateEmployeeCode();
                    IF NOT EXISTS (SELECT 1
                                   FROM   dbo.Niv_Staff_Details
                                   WHERE  employee_code = @EmployeeCode)
                        BREAK;
                    SET @EmployeeCode = NULL;
                    SET @Attempt     += 1;
                    WAITFOR DELAY '00:00:00.002';
                END
                IF @EmployeeCode IS NULL
                BEGIN
                    SET @StatusCode = 409;
                    SET @Message    = N'Unable to generate a unique employee code. Please retry.';
                END
            END
            -- 6d. Vendor record
            --     TODO(confirm): the original code stores @contractstatus in service_type and
            --     hard-codes contract_status = 'P'. Verify this mapping is intended.
            IF @StatusCode = 200
            BEGIN
                INSERT INTO dbo.Niv_Vendor
                       (society_id, name, contact_person, service_type, contract_start, contract_end,
                        contract_status, cont_code, phone)
                VALUES (@SocietyId, @guardname, @AdminId, 'GUARD', @contractstart, @contractend,
                        'P', @guardcontcode, ENCRYPTBYPASSPHRASE(@PassPhrase, @guardmobnumber));
                SET @VendorId = SCOPE_IDENTITY();
                --select @VendorId
            END
            -- 6e. Staff record + KYC address proof (same @SocietyId as the vendor row)
            --     KYC_doc_id is an IDENTITY column and must not be inserted. The document type
            --     goes in document_name_id (the FK must be defined on that column).
            IF @StatusCode = 200
            BEGIN
                INSERT INTO dbo.Niv_Staff_Details
                       (soc_id, staff_type, employee_code, joining_date, exit_date, vendor_id, status)
                VALUES (@SocietyId, 'G', @EmployeeCode, @contractstart, @contractend, @VendorId, 'P');
                INSERT INTO dbo.NIV_Vendor_KYC_Documents WITH (ROWLOCK)
                       (vendorid, user_type, soc_id, document_name_id, version, status, reject_reason,
                        uploaded_on, reviewed_on, approved_on, updated_on, approved_by, approver_name,
                        is_active, document_url)
                VALUES (@VendorId, 'G', @SocietyId, @documentid, 1, 'P', 'N.A.',
                        @Now, @EmptyDate, @EmptyDate, @EmptyDate, 0, 'N.A.',
                        'N', ENCRYPTBYPASSPHRASE(@PassPhrase, @document));
            END
            -- 6f. Registration OTP (same transaction: rolls back with the guard record)
            --     identifier = country code + mobile number (e.g. +919876543210).
            --     usp_verify_otp must be called with the same vendor_id, identifier and
            --     otp_type ('GUARD_REG').
            IF @StatusCode = 200
            BEGIN
                SET @OtpIdentifier = 'M';
                EXEC dbo.usp_generate_otp_guard
                     @vendor_id   = @VendorId,
                     @identifier  = @OtpIdentifier,
                     @otp_type    = @OtpType,
                     @ttl_seconds = @OtpTtlSec,
                     @otp         = @Otp OUTPUT;
                IF @Otp IS NULL
                BEGIN
                    SET @StatusCode = 500;
                    SET @Message    = N'Unable to generate OTP. Please try again later.';
                END
            END
            -- 6g. Registration token: 256 random bits + UTC time suffix
            IF @StatusCode = 200
            BEGIN
                SET @Token = @TokenPrefix
                           + CONVERT(VARCHAR(64), CRYPT_GEN_RANDOM(32), 2)
                           + '_'
                           + CAST(YEAR(@UtcNow) AS VARCHAR(4)) + '-'
                           + RIGHT('0'      + CAST(DATEPART(SECOND,      @UtcNow) AS VARCHAR(2)), 2)   -- seconds, 2 digits
                           + RIGHT('000000' + CAST(DATEPART(MICROSECOND, @UtcNow) AS VARCHAR(6)), 6);  -- microseconds, 6 digits
                SET @ExpiresAt = DATEADD(DAY, 1, @Now);     -- Token valid for 24 hours
                -- updated_on uses the empty-date sentinel because the row has not been updated yet
                INSERT INTO dbo.NIV_Guard_Registration_Token
                       (vid, session_token, is_registration_completed, ip_address, user_agent,
                        current_step, created_on, updated_on, expires_at, isactive)
                VALUES (@VendorId, ENCRYPTBYPASSPHRASE(@PassPhrase, @Token), 'N', @ipadd, @dinfo,
                        @RegistrationStep, @Now, @EmptyDate, @ExpiresAt, 'A');
            END
            -- Commit only when every step succeeded, otherwise undo everything
            IF @StatusCode = 200
            BEGIN
                COMMIT TRANSACTION;
                SET @StatusCode = 201;      -- Created
                SET @Message    = N'Success';
                -- NULL values are omitted by FOR JSON, so "otp" only appears when the flag is on
                SELECT @Data = (SELECT @EmployeeCode                                       AS employeeCode,
                                       @Token                                              AS registrationToken,
                                       @ExpiresAt                                          AS tokenExpiresAt,
                                       CASE WHEN @ReturnOtpInResponse = 1 THEN @Otp END    AS otp,
                                       @OtpTtlSec                                          AS otpExpiresInSeconds
                                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
            END
            ELSE
            BEGIN
                ROLLBACK TRANSACTION;
            END
        END
    END TRY
    BEGIN CATCH
        -- 1. Capture everything first, before any other statement can reset it
        DECLARE @ErrMsg   NVARCHAR(4000) = ERROR_MESSAGE();
        DECLARE @ErrLine  INT            = ERROR_LINE();
        DECLARE @ErrProc  NVARCHAR(200)  = ISNULL(ERROR_PROCEDURE(), OBJECT_NAME(@@PROCID));
        DECLARE @TraceId  UNIQUEIDENTIFIER = NEWID();
        SET @ErrNumber = ERROR_NUMBER();
        -- 2. Roll back BEFORE logging (with XACT_ABORT ON the transaction is doomed,
        --    and an insert inside it would be rolled back with everything else)
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @Data       = NULL;
        SET @ErrorField = NULL;
        IF @ErrNumber IN (2601, 2627)
        BEGIN
            SET @StatusCode = 409;
            SET @Message    = N'A duplicate record was detected. Please retry.';
        END
        ELSE IF @ErrNumber = 547
        BEGIN
            -- FK / CHECK constraint violation: a referenced value (e.g. KYC document type) is not valid.
            -- The details go to the error log so the cause is not lost.
            SET @StatusCode  = 422;
            SET @Message     = N'A referenced record (for example the KYC document type) is not valid.';
            SET @ReferenceId = CONVERT(VARCHAR(36), @TraceId);
            BEGIN TRY
                INSERT INTO dbo.Niv_Error_Log
                       (trace_id, procedure_name, error_number, error_message, error_line, created_on)
                VALUES (@TraceId, @ErrProc, @ErrNumber, @ErrMsg, @ErrLine, GETDATE());
            END TRY
            BEGIN CATCH
                -- swallow: response still returns with its referenceId
            END CATCH
        END
        ELSE IF @ErrNumber = 50001
        BEGIN
            SET @StatusCode = 429;
            SET @Message    = N'Too many OTP requests. Try again later.';
        END
        ELSE
        BEGIN
            SET @StatusCode  = 500;
            SET @Message     = N'An unexpected error occurred. Please try again later.';
            SET @ReferenceId = CONVERT(VARCHAR(36), @TraceId);
            -- 3. Log it. A logging failure must never replace the real response.
            BEGIN TRY
                INSERT INTO dbo.Niv_Error_Log
                       (trace_id, procedure_name, error_number, error_message, error_line, created_on)
                VALUES (@TraceId, @ErrProc, @ErrNumber, @ErrMsg, @ErrLine, GETDATE());
            END TRY
            BEGIN CATCH
                -- swallow: response still returns with its referenceId
            END CATCH
        END
    END CATCH
    /* ------------------------------------------------------------------
       7. JSON response envelope (same shape for success and failure)
          - meta is built with INCLUDE_NULL_VALUES so referenceId is always present.
          - errorField is omitted from the JSON when it is NULL.
          - data is {} when there is no payload.
       ------------------------------------------------------------------ */
    SELECT @Meta = (SELECT CONVERT(VARCHAR(23), SYSUTCDATETIME(), 126) + 'Z' AS [timestamp],
                           @ReferenceId                                      AS referenceId
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES);
    SELECT @Response = (SELECT CAST(CASE WHEN @StatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS success,
                               @StatusCode                                                             AS statusCode,
                               @Message                                                                AS message,
                               @ErrorField                                                             AS errorField,
                               JSON_QUERY(ISNULL(@Data, N'{}'))                                        AS data,
                               JSON_QUERY(@Meta)                                                       AS meta
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
    -- Plain HTTP status exposed three ways so the caller never has to parse the JSON:
    --   1. result column  httpStatus
    --   2. procedure RETURN value
    --   3. "statusCode" inside the JSON body
    SELECT @StatusCode AS httpStatus,
           @Response   AS response;
    RETURN @StatusCode;
END
GO
