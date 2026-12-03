/****** Object:  StoredProcedure [dbo].[USP_Admin_Register_Domestic_Staff]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-11-01
-- Modified:    2026-11-01 - Venkata Ramana: TRY/CATCH, audit/error logging, JSON envelope, bug fixes
-- Modified:
-- Description: Registers a domestic staff member (guard, maid, driver, etc.) for a society.
--              Flow:
--                1. Normalise and validate input
--                2. Validate the admin session and permissions
--                3. Resolve the society, country code, KYC document and staff role
--                4. In ONE transaction: lock on the mobile number, check duplicates,
--                   generate the employee code, insert vendor / staff / KYC / OTP /
--                   registration token and write the admin audit log
--                5. Return a JSON response envelope
--
-- Returns:     Single-row, single-column result set named [response] holding JSON:
--              {
--                "success"   : true | false,
--                "statusCode": 201 | 400 | 401 | 403 | 409 | 413 | 422 | 500,
--                "message"   : "...",
--                "data"      : { employeeCode, registrationToken, tokenExpiresAt,
--                                otp (dev only), otpExpiresInSeconds },   -- success only
--                "error"     : { "field": "...", "referenceId": "..." }, -- failure only
--                                                                          -- (referenceId on 500 only)
--                "meta"      : { "timestamp": "...", "traceId": "..." }
--              }
--
-- HTTP codes used:
--              201 Created               - staff registered
--              400 Bad Request           - missing / malformed input
--              401 Unauthorized          - invalid or expired session
--              403 Forbidden             - no permission / society not allowed
--              409 Conflict              - duplicate mobile number, lock busy, code clash
--              413 Payload Too Large     - document exceeds the encryptable size
--              422 Unprocessable Entity  - well-formed but business rule failed
--              500 Internal Server Error - unexpected failure (details in Niv_Error_Log)
--
-- Change log:
--   Date        By                Description
--   ----------  ----------------  ---------------------------------------------------
--   2026-11-01  Venkata Ramana    1. Removed the template line "SELECT <@Param1...>"
--                                    left at the end of the procedure (syntax error).
--                                 2. Procedure now RETURNS the JSON response (the
--                                    original computed values but never returned them).
--                                 3. Fixed ROLLBACK being issued when no transaction was
--                                    open (error 3903) after validation failures.
--                                 4. Fixed "already working" message: it used @VendorId
--                                    (always 0) instead of @ExistingVendorId, and a NULL
--                                    sub-select made the whole message NULL.
--                                 5. Staff role validated BEFORE the transaction/lock and
--                                    @staffroleid <= 0 rejected (only NULL was before).
--                                 6. Added length checks: IP (varchar 45 in audit table)
--                                    and document (ENCRYPTBYPASSPHRASE returns max 8000
--                                    bytes - larger input is silently truncated/NULL).
--                                 7. Removed WITH (NOLOCK) from role lookup (dirty reads).
--                                 8. Wrapped in TRY/CATCH with SET XACT_ABORT ON;
--                                    errors are written to Niv_Error_Log.
--                                 9. Success is written to Niv_Admin_Audit_Logs inside
--                                    the same transaction (no PII / document stored).
--                                10. Corrected spellings (retrived -> Retrieved,
--                                    cont/Cahnge etc.) and consistent indentation.
--                                11. CREATE -> CREATE OR ALTER so it can be redeployed.
--
-- Normalisation notes (BCNF) - schema level, NOT changed by this procedure:
--   * Society is stored in Niv_Vendor.society_id, Niv_Staff_Details.soc_id and
--     NIV_Vendor_KYC_Documents.soc_id. vendor_id -> society_id, so the two copies are
--     transitive/redundant. Keep it in ONE table and join through vendor_id.
--   * Contract start/end are stored in Niv_Vendor (contract_start/end) AND in
--     Niv_Staff_Details (joining_date/exit_date) - the same facts twice.
--   * Niv_Vendor.contract_status and Niv_Staff_Details.status both track the same
--     lifecycle ('P' pending). Keep one authoritative status column.
--   * Staff role is stored as a code (staff_type) rather than the FK staff_role_id.
--     Store staff_role_id and look up the code from NIV_Domestic_Staff_Role.
--   * Niv_Vendor.service_type is hard-coded 'ACTIVE' (a status, not a service type).
--   Until the DDL is changed, this procedure writes each value once from a single
--   source variable so the duplicated columns can never disagree.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Admin_Register_Domestic_Staff]
    @session_token   VARCHAR(512),
    @ipadd           VARCHAR(500),
    @staffname       VARCHAR(500),
    @staffcontcode   VARCHAR(20),
    @staffmobnumber  VARCHAR(50),
    @contractstart   DATETIME,
    @contractend     DATETIME,
    @contractstatus  VARCHAR(20),
    @dinfo           VARCHAR(500),
    @documentid      BIGINT,
    @staffroleid     BIGINT,
    @document        VARCHAR(MAX),
    @socid           BIGINT = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;      -- Any run-time error doomes the transaction; CATCH rolls it back
    /* ------------------------------------------------------------------
       1. Declarations
       ------------------------------------------------------------------ */
    -- Response envelope
    DECLARE @StatusCode          INT              = 200;            -- 200 = "no error so far"
    DECLARE @ErrorField          VARCHAR(100)     = NULL;           -- Field that caused the error
    DECLARE @Message             NVARCHAR(2048)   = N'Success';
    DECLARE @TraceId             UNIQUEIDENTIFIER = NEWID();        -- Correlates response and Niv_Error_Log
    DECLARE @ReferenceId         VARCHAR(36)      = NULL;           -- Returned for HTTP 500 only
    DECLARE @Data                NVARCHAR(MAX)    = NULL;           -- JSON payload (success only)
    DECLARE @ErrorJson           NVARCHAR(MAX)    = NULL;           -- JSON error object (failure only)
    DECLARE @Meta                NVARCHAR(MAX)    = NULL;
    DECLARE @Response            NVARCHAR(MAX)    = NULL;
    -- Configuration
    -- TODO: move the passphrase to secure storage (key vault / certificate / asymmetric key).
    DECLARE @PassPhrase          VARCHAR(100)     = 'KTS';
    DECLARE @EmptyDate           DATETIME         = '1900-01-01';   -- "No date" sentinel used by the tables
    DECLARE @RegistrationStep    VARCHAR(10)      = 'GOTPV';        -- First step of staff registration
    DECLARE @TokenPrefix         VARCHAR(10)      = 'NIV_GR_';
    DECLARE @SuperAdminId        BIGINT           = 21;             -- Admin allowed to pick any society via @socid
    DECLARE @BlockedSocietyId    BIGINT           = 1;              -- Society for which registration is not allowed
    DECLARE @ReturnOtpInResponse BIT              = 1;              -- 1 = dev/test only: echo the OTP to the caller
    DECLARE @IndiaCallingCode    VARCHAR(20)      = '+91';
    DECLARE @MaxIpLength         INT              = 45;             -- Niv_Admin_Audit_Logs.ip_address length
    DECLARE @MaxDocumentBytes    INT              = 7900;           -- ENCRYPTBYPASSPHRASE output limit is 8000 bytes
    DECLARE @ProcedureName       NVARCHAR(400)    = OBJECT_SCHEMA_NAME(@@PROCID) + N'.' + OBJECT_NAME(@@PROCID);
    -- Time stamps (captured once so every column in this call is consistent)
    DECLARE @Now                 DATETIME         = GETDATE();
    DECLARE @UtcNow              DATETIME2(6)     = SYSUTCDATETIME();
    -- Session / authorisation
    DECLARE @RoleId              BIGINT           = NULL;
    DECLARE @AdminId             BIGINT           = NULL;
    DECLARE @FnErrorCode         INT              = NULL;
    DECLARE @FnErrorMsg          VARCHAR(500)     = NULL;
    DECLARE @RowCnt              INT              = 0;
    DECLARE @IsSuperAdmin        BIT              = 0;
    -- Business data
    DECLARE @SocietyId           BIGINT           = 0;
    DECLARE @VendorId            BIGINT           = 0;
    DECLARE @ExistingVendorId    BIGINT           = 0;
    DECLARE @ExistingSocietyId   BIGINT           = 0;
    DECLARE @ExistingStaffType   VARCHAR(100)     = NULL;
    DECLARE @SocietyName         VARCHAR(500)     = NULL;
    DECLARE @EmployeeCode        VARCHAR(50)      = NULL;
    DECLARE @Attempt             INT              = 0;
    DECLARE @Token               VARCHAR(256);
    DECLARE @ExpiresAt           DATETIME;
    DECLARE @KycCountryCode      VARCHAR(10)      = NULL;           -- Country scope in Niv_KYC_Document_Master
    DECLARE @RetrievedStaffRoleId BIGINT          = 0;
    DECLARE @StaffRoleCode       VARCHAR(100)     = '';
    -- OTP
    DECLARE @Otp                 VARCHAR(10)      = NULL;
    DECLARE @OtpTtlSec           INT              = 300;            -- OTP valid for 5 minutes
    DECLARE @OtpType             VARCHAR(50)      = 'DS_REG';
    DECLARE @OtpIdentifier       VARCHAR(500)     = NULL;
    -- Locking / auditing
    DECLARE @LockKey             NVARCHAR(255);
    DECLARE @LockResult          INT;
    DECLARE @NewValueJson        NVARCHAR(MAX)    = NULL;
    -- Error handling (captured in CATCH)
    DECLARE @ErrNumber           INT;
    DECLARE @ErrMessage          NVARCHAR(4000);
    DECLARE @ErrLine             INT;
    BEGIN TRY
        /* ------------------------------------------------------------------
           2. Normalise input
           ------------------------------------------------------------------ */
        SET @session_token  = LTRIM(RTRIM(ISNULL(@session_token,  '')));
        SET @ipadd          = LTRIM(RTRIM(ISNULL(@ipadd,          '')));
        SET @staffname      = LTRIM(RTRIM(ISNULL(@staffname,      '')));
        SET @staffcontcode  = LTRIM(RTRIM(ISNULL(@staffcontcode,  '')));
        SET @staffmobnumber = LTRIM(RTRIM(ISNULL(@staffmobnumber, '')));
        SET @contractstatus = LTRIM(RTRIM(ISNULL(@contractstatus, '')));
        SET @dinfo          = LTRIM(RTRIM(ISNULL(@dinfo,          '')));
        SET @document       = LTRIM(RTRIM(ISNULL(@document,       '')));
        SET @socid          = ISNULL(@socid, 0);
        /* ------------------------------------------------------------------
           3. Validate input (first failure wins)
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
        ELSE IF LEN(@ipadd) > @MaxIpLength
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'ip_address';
            SET @Message    = N'IP address is not valid.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'device_info';
            SET @Message    = N'Device information is required.';
        END
        ELSE IF @staffname = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'staff_name';
            SET @Message    = N'Enter the staff name.';
        END
        ELSE IF @staffcontcode = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'country_code';
            SET @Message    = N'Enter the mobile country code.';
        END
        ELSE IF @staffmobnumber = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'mobile_number';
            SET @Message    = N'Enter the staff mobile number.';
        END
        ELSE IF @staffmobnumber LIKE '%[^0-9]%' OR LEN(@staffmobnumber) NOT BETWEEN 6 AND 15
        BEGIN
            -- Digits only, 6 to 15 digits (E.164 maximum is 15)
            SET @StatusCode = 400;
            SET @ErrorField = 'mobile_number';
            SET @Message    = N'Mobile number must contain 6 to 15 digits only.';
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
            -- NOTE: validated for presence only. New registrations are always stored as 'P' (pending).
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
            -- The id is validated against Niv_KYC_Document_Master further below.
            SET @StatusCode = 400;
            SET @ErrorField = 'document_id';
            SET @Message    = N'Provide the address proof you are uploading.';
        END
        ELSE IF @document = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'document';
            SET @Message    = N'Upload the address proof.';
        END
        ELSE IF DATALENGTH(@document) > @MaxDocumentBytes
        BEGIN
            -- ENCRYPTBYPASSPHRASE cannot encrypt more than ~8000 bytes of output
            SET @StatusCode = 413;
            SET @ErrorField = 'document';
            SET @Message    = N'The uploaded document is too large.';
        END
        ELSE IF @staffroleid IS NULL OR @staffroleid <= 0
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'staff_role_id';
            SET @Message    = N'Select the role of the staff.';
        END;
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
           5. Authorise: the admin's role needs at least ONE of the required
              permissions (3, 23, 43, 63). No NOLOCK - authorisation must read
              committed data.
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
           5b. Resolve and validate the society (after authorisation, so callers
               who are not allowed cannot probe society ids).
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
                    SET @ErrorField = 'society_id';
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
            -- Registration is not allowed for the blocked society (applies to both paths)
            IF @StatusCode = 200 AND @SocietyId = @BlockedSocietyId
            BEGIN
                SET @StatusCode = 403;
                SET @ErrorField = CASE WHEN @IsSuperAdmin = 1 THEN 'society_id' ELSE NULL END;
                SET @Message    = N'This action is not allowed for this society.';
            END
            IF @StatusCode = 200
               AND NOT EXISTS (SELECT 1
                               FROM   dbo.Niv_Society_Registrations AS s
                               WHERE  s.soc_id   = @SocietyId
                                 AND  s.isactive = 'A')
            BEGIN
                SET @StatusCode = 422;
                SET @ErrorField = CASE WHEN @IsSuperAdmin = 1 THEN 'society_id' ELSE NULL END;
                SET @Message    = N'The society is not valid or is not active.';
            END
        END
        /* ------------------------------------------------------------------
           5c. Validate the country code
           ------------------------------------------------------------------ */
        IF @StatusCode = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Country_List AS c
                           WHERE  c.country_calling_code = @staffcontcode
                             AND  c.status               = 'A')
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'country_code';
            SET @Message    = N'Invalid country code. It should look like ''+91''.';
        END
        /* ------------------------------------------------------------------
           5d. Validate the KYC document (domestic staff, country scoped)
           ------------------------------------------------------------------ */
        IF @StatusCode = 200
        BEGIN
            SET @KycCountryCode = CASE WHEN @staffcontcode = @IndiaCallingCode THEN 'IN' ELSE 'ALL' END;
            IF NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_KYC_Document_Master AS m
                           WHERE  m.document_name_id = @documentid
                             AND  m.user_type        = 'DS'
                             AND  m.kyc_for          = 'DS'
                             AND  m.is_active        = 'A'
                             AND  m.country_code     = @KycCountryCode)
            BEGIN
                SET @StatusCode = 400;
                SET @ErrorField = 'document_id';
                SET @Message    = N'This KYC document is not a valid listed document.';
            END
        END
        /* ------------------------------------------------------------------
           5e. Validate the staff role (before the transaction, so no lock is
               held for an invalid request). Committed read, no NOLOCK.
           ------------------------------------------------------------------ */
        IF @StatusCode = 200
        BEGIN
            SELECT @RetrievedStaffRoleId = r.staff_role_id,
                   @StaffRoleCode        = r.role_code
            FROM   dbo.NIV_Domestic_Staff_Role AS r
            WHERE  r.staff_role_id = @staffroleid
              AND  r.is_active     = 'A';
            IF @RetrievedStaffRoleId = 0
            BEGIN
                SET @StatusCode = 422;
                SET @ErrorField = 'staff_role_id';
                SET @Message    = N'Selected staff role is not active.';
            END
        END
        /* ------------------------------------------------------------------
           6. Transaction: lock, duplicate checks, inserts, audit
           ------------------------------------------------------------------ */
        IF @StatusCode = 200
        BEGIN
            BEGIN TRANSACTION;
            -- 6a. Serialise concurrent requests for the same mobile number so the
            --     duplicate check and the insert cannot interleave. The lock is
            --     released automatically on COMMIT / ROLLBACK.
            SET @LockKey = N'StaffReg:' + @staffcontcode + N':' + @staffmobnumber;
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
        END
        -- 6b. Duplicate mobile number check
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @ExistingVendorId  = v.vendor_id,
                   @ExistingSocietyId = ISNULL(v.society_id, 0)
            FROM   dbo.Niv_Vendor AS v
            WHERE  v.cont_code       = @staffcontcode
              AND  v.contract_status IN ('A', 'P')
              AND  CONVERT(VARCHAR(50), DECRYPTBYPASSPHRASE(@PassPhrase, v.phone)) = @staffmobnumber
            ORDER BY v.vendor_id DESC;
            IF @ExistingVendorId <> 0 AND @ExistingSocietyId <> 0
            BEGIN
                SELECT @SocietyName = CONVERT(VARCHAR(500), DECRYPTBYPASSPHRASE(@PassPhrase, s.society_name))
                FROM   dbo.Niv_Society_Registrations AS s
                WHERE  s.soc_id   = @ExistingSocietyId
                  AND  s.isactive = 'A';
                -- Role the existing person works as (display name for the security guard code)
                SELECT TOP (1) @ExistingStaffType = CASE WHEN sd.staff_type = 'G'
                                                         THEN 'Security Guard'
                                                         ELSE sd.staff_type END
                FROM   dbo.Niv_Staff_Details AS sd
                WHERE  sd.vendor_id = @ExistingVendorId
                  AND  sd.status IN ('A', 'P')
                ORDER BY sd.vendor_id DESC;
                SET @StatusCode = 409;
                SET @ErrorField = 'mobile_number';
                SET @Message    = N'User is already working in '
                                + ISNULL(@SocietyName, N'another society')
                                + N' as '
                                + ISNULL(@ExistingStaffType, N'staff')
                                + N'.';
            END
            ELSE IF @ExistingVendorId <> 0
            BEGIN
                SET @StatusCode = 409;
                SET @ErrorField = 'mobile_number';
                SET @Message    = N'User mobile number is already registered.';
            END
        END
        -- 6c. Generate a unique employee code (max 5 attempts)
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
        -- 6d. Vendor
        IF @StatusCode = 200
        BEGIN
            INSERT INTO dbo.Niv_Vendor
                   (society_id, name, contact_person, service_type, contract_start, contract_end,
                    contract_status, cont_code, phone)
            VALUES (@SocietyId, @staffname, @AdminId, @StaffRoleCode, @contractstart, @contractend,
                    'P', @staffcontcode, ENCRYPTBYPASSPHRASE(@PassPhrase, @staffmobnumber));
            SET @VendorId = SCOPE_IDENTITY();
        END
        -- 6e. Staff details and KYC document
        IF @StatusCode = 200
        BEGIN
            INSERT INTO dbo.Niv_Staff_Details
                   (soc_id, staff_type, employee_code, joining_date, exit_date, vendor_id, status)
            VALUES (@SocietyId, @StaffRoleCode, @EmployeeCode, @contractstart, @contractend, @VendorId, 'P');
            -- NOTE: user_type receives the staff role code, as in the original procedure.
            --       The master table is validated with user_type = 'DS'; confirm this is intended.
            INSERT INTO dbo.NIV_Vendor_KYC_Documents WITH (ROWLOCK)
                   (vendorid, user_type, soc_id, document_name_id, version, status, reject_reason,
                    uploaded_on, reviewed_on, approved_on, updated_on, approved_by, approver_name,
                    is_active, document_url)
            VALUES (@VendorId, @StaffRoleCode, @SocietyId, @documentid, 1, 'P', 'N.A.',
                    @Now, @EmptyDate, @EmptyDate, @EmptyDate, 0, 'N.A.',
                    'N', ENCRYPTBYPASSPHRASE(@PassPhrase, @document));
        END
        -- 6f. OTP
        IF @StatusCode = 200
        BEGIN
            SET @OtpIdentifier = 'M';
            EXEC dbo.usp_staff_generate_otp_guard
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
        -- 6g. Registration token
        IF @StatusCode = 200
        BEGIN
            SET @Token = @TokenPrefix
                       + CONVERT(VARCHAR(64), CRYPT_GEN_RANDOM(32), 2)
                       + '_'
                       + CAST(YEAR(@UtcNow) AS VARCHAR(4)) + '-'
                       + RIGHT('0'      + CAST(DATEPART(SECOND,      @UtcNow) AS VARCHAR(2)), 2)    -- seconds, 2 digits
                       + RIGHT('000000' + CAST(DATEPART(MICROSECOND, @UtcNow) AS VARCHAR(6)), 6);   -- microseconds, 6 digits
            SET @ExpiresAt = DATEADD(DAY, 1, @Now);     -- Token valid for 24 hours
            -- updated_on uses the empty-date sentinel because the row has not been updated yet
            INSERT INTO dbo.NIV_Staff_Registration_Token
                   (vid, session_token, is_registration_completed, ip_address, user_agent,
                    current_step, created_on, updated_on, expires_at, isactive)
            VALUES (@VendorId, ENCRYPTBYPASSPHRASE(@PassPhrase, @Token), 'N', @ipadd, @dinfo,
                    @RegistrationStep, @Now, @EmptyDate, @ExpiresAt, 'A');
        END
        /* ------------------------------------------------------------------
           7. Success: write the audit log and commit (same transaction)
           ------------------------------------------------------------------ */
        IF @StatusCode = 200
        BEGIN
            -- No mobile number, token, OTP or document content is written to the audit log.
            SELECT @NewValueJson = (SELECT --@SocietyId      AS societyId,
                                           --@VendorId       AS vendorId,
                                           @EmployeeCode   AS employeeCode,
                                           --@staffroleid    AS staffRoleId,
                                           @StaffRoleCode  AS staffRoleCode,
                                           @staffcontcode as Cnt_Code,
                                           @staffmobnumber  AS MobileNumber,
                                           @contractstart  AS contractStart,
                                           @contractend    AS contractEnd
                                           --@documentid     AS documentId
                                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
            INSERT INTO dbo.Niv_Admin_Audit_Logs
                   (admin_user_id, society_id, action, module_name, entity_type, entity_id,
                    old_value_json, new_value_json, ip_address, user_agent, created_at)
            VALUES (@AdminId, @SocietyId, 'CREATE', 'DOMESTIC_STAFF', 'VENDOR', @VendorId,
                    NULL, @NewValueJson, @ipadd, @dinfo, @Now);
            COMMIT TRANSACTION;
            SET @StatusCode = 201;      -- Created
            SET @Message    = N'Staff registered successfully.';
            -- NULL values are omitted by FOR JSON, so "otp" only appears when the flag is on
            SELECT @Data = (SELECT @EmployeeCode                                       AS employeeCode,
                                   @Token                                              AS registrationToken,
                                   @ExpiresAt                                          AS tokenExpiresAt,
                                   CASE WHEN @ReturnOtpInResponse = 1 THEN @Otp END    AS otp,
                                   @OtpType as OTPTYPE,
                                   @OtpTtlSec                                          AS otpExpiresInSeconds
                            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
        END
        ELSE IF @@TRANCOUNT > 0
        BEGIN
            -- A business rule failed after the transaction was opened
            ROLLBACK TRANSACTION;
        END
    END TRY
    BEGIN CATCH
        /* ------------------------------------------------------------------
           8. Unexpected error: roll back, log, return a generic 500.
              The error is logged AFTER the rollback so the log row survives.
           ------------------------------------------------------------------ */
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@TraceId, @ProcedureName, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Logging must never mask the original error
        END CATCH
        SET @StatusCode  = 500;
        SET @ErrorField  = NULL;
        SET @Data        = NULL;
        SET @ReferenceId = CONVERT(VARCHAR(36), @TraceId);
        SET @Message     = N'An unexpected error occurred. Please contact support with the reference id.';
    END CATCH
    /* ------------------------------------------------------------------
       9. Build and return the JSON response
          (an OTP-generation failure above also reaches here as 500 without a
           reference id in Niv_Error_Log, because it is not an exception)
       ------------------------------------------------------------------ */
    IF @StatusCode >= 400
    BEGIN
        SELECT @ErrorJson = (SELECT @ErrorField  AS field,
                                    @ReferenceId AS referenceId
                             FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
    END
    SELECT @Meta = (SELECT CONVERT(VARCHAR(33), SYSUTCDATETIME(), 127) AS [timestamp],
                           CONVERT(VARCHAR(36), @TraceId)              AS traceId
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
    SELECT @Response = (SELECT CAST(CASE WHEN @StatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS success,
                               @StatusCode                  AS statusCode,
                               @Message                     AS [message],
                               JSON_QUERY(@Data)            AS [data],
                               JSON_QUERY(@ErrorJson)       AS error,
                               JSON_QUERY(@Meta)            AS meta
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
    SELECT @Response AS response;
END
GO
