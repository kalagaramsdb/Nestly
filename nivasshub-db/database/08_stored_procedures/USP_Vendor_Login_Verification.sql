/****** Object:  StoredProcedure [dbo].[USP_Vendor_Login_Verification]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  25-Oct-2026
-- Modified:     25-Oct-2026 - Full refactor: bug fixes, TRY/CATCH + transaction,
--               JSON response envelope, HTTP status codes, spelling, indentation.
-- Modified:     30-Oct-2026 - Plain refresh token is now returned in data.refreshToken
--               on HTTP 200 (see change log #23).
-- Modified:     04-Nov-2026 - Vendor / KYC / staff checks fixed and given unique codes,
--               success payload key corrected, session update re-scoped to the exact
--               session, errors in the CATCH block are logged to dbo.Niv_Error_Log
--               (see change log #24 - #29).
-- Modified:     03-Dec-2026 - Error 4083 fix: the session UPDATE no longer relies on
--               @@ROWCOUNT (OUTPUT ... INTO is used instead) and the result set returned
--               by dbo.usp_verify_otp_guard is captured so it never reaches the caller
--               (see change log #30 - #31).
-- Modified:     <next modification - date / name / reason>
-- Description:  Verifies the OTP (type 'GL' = guard login, identifier 'M' = mobile)
--               that a vendor submits right after the first step of vendor login.
--
--               Flow:
--                 1. Trim and validate the input parameters.
--                 2. Validate the client IP address (IPv4 / IPv6).
--                 3. Resolve the vendor and society from the active session token.
--                 4. Confirm the society is active.
--                 5. Confirm the vendor is eligible to log in:
--                      - contract is not pending
--                      - KYC documents are completed
--                      - staff record is active
--                 6. Load the latest OTP record for the vendor and evaluate it:
--                      - not found           -> 404
--                      - already verified    -> 409 (tells the client the next step)
--                      - attempts exceeded   -> 423
--                      - expired             -> OTP is regenerated and re-sent -> 410
--                      - otherwise           -> OTP is verified through dbo.usp_verify_otp_guard
--                                               (wrong OTP -> 422, correct OTP -> 200)
--                 7. On success the session is refreshed (new refresh token, device,
--                    IP, last activity, expiry) and the new refresh token is returned
--                    to the caller in data.refreshToken.
--                 8. Unexpected errors are rolled back, written to dbo.Niv_Error_Log
--                    (keyed by the same requestId returned to the client) and reported
--                    to the caller as HTTP 500 without any internal detail.
--                 9. A single JSON document is returned to the caller.
--
-- Parameters:
--   @session_token  VARCHAR(MAX)   Plain session token issued at the first login step.
--   @ipadd          VARCHAR(500)   Client IP address (IPv4 or IPv6, no zone id).
--   @dinfo          VARCHAR(500)   Client device information.
--   @otp            VARCHAR(20)    OTP entered by the vendor.
--   (Parameter names are intentionally unchanged so existing callers do not break.)
--
-- Returns:      One row, one column (response_json) containing a JSON envelope:
--               {
--                 "success"    : true | false,
--                 "statusCode" : <HTTP status code>,
--                 "message"    : "<human readable message>",
--                 "data"       : { ... } | null,
--                 "error"      : { "code": "<MACHINE_CODE>", "field": "<param>" | null } | null,
--                 "meta"       : { "timestamp": "<UTC ISO-8601>", "requestId": "<guid>" }
--               }
--
--               Success example (HTTP 200):
--               {"success":true,"statusCode":200,"message":"OTP verified successfully. Please create your MPIN to continue.",
--                "data":{"otpVerified":true,"mpinRequired":true,"nextStep":"CREATE_MPIN","refreshToken":"123_refresh_9F2C..."},
--                "error":null,
--                "meta":{"timestamp":"2026-11-04T07:00:00.123Z","requestId":"0F8FAD5B-D9CB-469F-A165-70867728950E"}}
--
--               Error example (HTTP 422):
--               {"success":false,"statusCode":422,"message":"Invalid OTP. Please check and try again.",
--                "data":null,"error":{"code":"INVALID_OTP","field":"otp"},
--                "meta":{"timestamp":"2026-11-04T07:00:00.123Z","requestId":"7C9E6679-7425-40DE-944B-E07FC1F90AE7"}}
--
--               NOTE: data.refreshToken is a long-lived credential. It is returned ONLY on
--               HTTP 200. Send it over HTTPS only and never log the response_json column.
--
-- HTTP status / error code map (every business outcome has its own code):
--   200  OTP_VERIFIED            OTP verified, session refreshed (data.nextStep = CREATE_MPIN | LOGIN,
--                                data.refreshToken = new refresh token)
--   400  MISSING_SESSION_TOKEN   session_token not supplied      (request validation family:
--   400  MISSING_IP_ADDRESS      ipadd not supplied               malformed / incomplete request)
--   400  MISSING_DEVICE_INFO     dinfo not supplied
--   400  MISSING_OTP             otp not supplied
--   400  INVALID_IP_ADDRESS      ipadd is not a valid IPv4 / IPv6 address
--   401  SESSION_INVALID         session token unknown, inactive or expired
--   403  SOCIETY_INACTIVE        society not found / not active
--   403  VENDOR_NOT_ACTIVE       vendor contract is pending
--   403  VENDOR_KYC_INCOMPLETE   vendor KYC documents are pending / rejected
--   403  STAFF_NOT_ACTIVE        vendor staff record is pending / not active
--   404  OTP_NOT_FOUND           no OTP has been issued for this vendor
--   409  OTP_ALREADY_VERIFIED    OTP was already used (data.nextStep tells the client what to do)
--   410  OTP_EXPIRED             OTP expired, a new OTP has been sent
--   422  INVALID_OTP             OTP value is wrong
--   423  OTP_ATTEMPTS_EXCEEDED   too many attempts, OTP is locked
--   429  OTP_RATE_LIMITED        OTP guard refused to issue a new OTP
--   500  INTERNAL_SERVER_ERROR   unexpected error (details are NOT exposed to the client;
--                                they are stored in dbo.Niv_Error_Log under meta.requestId)
--
-- Dependencies:
--   Tables : dbo.NIV_Vendor_Sessions, dbo.NIV_Vendor_MPIN_Details,
--            dbo.NIV_Guard_Otp_Verifications, dbo.Niv_Society_Registrations,
--            dbo.Niv_Vendor, dbo.NIV_Vendor_KYC_Documents, dbo.Niv_Staff_Details,
--            dbo.Niv_Error_Log (INSERT only; see "Error log table" below)
--   Procs  : dbo.usp_generate_otp_guard, dbo.usp_verify_otp_guard
--   Needs database compatibility level >= 130 (STRING_SPLIT) and SQL Server 2016 SP1+ (CREATE OR ALTER).
--
-- Error log table (dbo.Niv_Error_Log):
--   error_log_id    BIGINT IDENTITY      auto increment, not supplied by this procedure
--   trace_id        UNIQUEIDENTIFIER     = meta.requestId returned to the client (NOT NULL)
--   procedure_name  NVARCHAR(200)        schema qualified procedure name
--   error_number    INT                  ERROR_NUMBER()
--   error_message   NVARCHAR(4000)       ERROR_MESSAGE()  (column is 8000 bytes = 4000 characters)
--   error_line      INT                  ERROR_LINE()
--   created_on      DATETIME             time the error was logged (NOT NULL)
--   Only technical details are stored. Input parameters (session token, OTP) are
--   deliberately NOT logged because they are credentials.
--
-- Assumptions (please confirm):
--   A1. dbo.usp_verify_otp_guard increments the attempts counter on a wrong OTP and
--       marks the OTP as used on a correct one. It has an @is_valid OUTPUT parameter
--       and also returns a two column result set (is_valid, message).
--   A2. dbo.usp_generate_otp_guard returns a NULL OTP when it refuses to issue one
--       (rate limit / too many resends) and also delivers the OTP (SMS) itself.
--   A3. NIV_Vendor_Sessions.expires_on is NULL or a future date for a valid session.
--   A4. Flag values: sessions 'P', MPIN 'P', society 'A' (kept exactly as in the original).
--   A5. The first login step issues a SESSION token; this step may also be called with an
--       existing REFRESH token. Both columns are therefore matched (lookup and update).
--   A6. dbo.usp_verify_otp_guard does not issue its own ROLLBACK (INSERT ... EXEC cannot
--       be used with a procedure that rolls back a transaction).
--
-- Change log:
--   #  Type      Description
--   1  BUG       @ErrorField was used but never declared (procedure failed at runtime). Declared.
--   2  BUG       Validation failures did not stop execution; lookups and updates still ran.
--                Now every step is guarded by "@StatusCode IS NULL".
--   3  BUG       The refresh token was generated before @VendorId was known (token started with
--                "_refresh_") and was also rotated on failure paths. It is now generated only
--                after a successful OTP verification.
--   4  BUG       Main branch tested "@ErrorCode IS NOT NULL" (inverted logic), so the verify block
--                could never run on the happy path. Flow rewritten as one clear if / else chain.
--   5  BUG       OTP expiry check was inverted ("expires_at > GETDATE()" was treated as expired).
--   6  BUG       After calling the OTP generator the code tested the INPUT @Otp for NULL instead of
--                the generated @resendotp. Fixed.
--   7  BUG       Success was returned with HTTP 400 and an error code. Now HTTP 200 / success = true.
--   8  BUG       "is_used = 1" branch returned success without checking the OTP (replay risk) and
--                updated MPIN rows with a NULL id. Now returns 409 with the next step only.
--   9  BUG       UPDATE NIV_Vendor_MPIN_Details SET isactive='P' WHERE isactive='P' was a no-op
--                (and ran with a NULL id). Removed.
--  10  BUG       First error message said "Please enter your mobile number" for a missing session
--                token. Corrected. Error code 'session_token' replaced by MISSING_SESSION_TOKEN.
--  11  BUG       OTP lookup had no ORDER BY, so with several rows the result was random. Now
--                TOP (1) ... ORDER BY otp_id DESC.
--  12  BUG       Session update filtered only by vendor and society and refreshed every active
--                session of the vendor. Now it also matches the exact session token (see #26).
--  13  BUG       IPv6 validation accepted ":1::2" and "1::2:" (leading / trailing single colon in
--                a half of a compressed address). Fixed.
--  14  SECURITY Stored OTP was decrypted into a variable and compared in T-SQL. Removed; the guard
--                procedure is the single authority for OTP verification.
--  15  SECURITY NOLOCK (dirty reads) removed from authentication tables; the OTP row is read with
--                UPDLOCK so two parallel requests cannot verify the same OTP.
--  16  SECURITY The session lookup now rejects expired sessions (see A3).
--  17  SECURITY The generated OTP is never returned to the client.
--  18  FEATURE  TRY / CATCH, SET XACT_ABORT ON and BEGIN / COMMIT / ROLLBACK TRANSACTION.
--                Attempt counters written by the guard are committed on every handled outcome
--                (including "invalid OTP") and rolled back only on unexpected errors.
--  19  FEATURE  Single JSON envelope (success, statusCode, message, data, error, meta).
--  20  FEATURE  Unique, standard HTTP status codes and unique machine readable error codes.
--  21  CLEANUP  Removed unused variables (@MobileMinLen, @MobileMaxLen, @DataJson placeholder,
--                @otpexpiredate duplicates), hard coded literals moved to named constants,
--                CREATE replaced by CREATE OR ALTER, objects schema qualified (dbo.),
--                consistent naming, indentation and upper case keywords.
--  22  SPELLING "exceded" -> "exceeded", "Creeate" -> "Create", "procedd" -> "proceed",
--                "Cahnge" -> "Change" in this header, plus message grammar.
--  23  FEATURE  The new plain refresh token is returned as data.refreshToken on HTTP 200 only.
--                @PlainRefreshToken is no longer cleared inside the success branch; it is
--                cleared after the JSON response is built (and in the CATCH block).
--  24  BUG       Vendor contract / KYC / staff checks were a loose "IF ... ELSE IF" chain that
--                was not guarded as a whole: when the society check (or the session check) had
--                already set a status, the ELSE IF branches still ran and OVERWROTE it (e.g. a
--                403 SOCIETY_INACTIVE could become a different 403). All three checks now sit
--                inside one "@StatusCode IS NULL" block and run in a fixed order.
--  25  BUG       The success payload exposed the token under the key "Session_Token" although the
--                documented contract (and change #23) is data.refreshToken. Key corrected.
--  26  BUG       The exact-session filter in the session UPDATE had been commented out, so every
--                active session of the vendor was refreshed again (regression of #12). It is
--                restored, and now matches the refresh_token OR the session_token column exactly
--                like the lookup in 7.1 (matching refresh_token alone would update 0 rows when the
--                caller still holds the first-step SESSION token and raise error 50001).
--  27  SECURITY / CLEANUP  The three vendor eligibility checks used WITH (NOLOCK) and unqualified
--                table names. NOLOCK removed (dirty reads on an authorization decision; see #15),
--                tables schema qualified, "SELECT *" replaced by "SELECT 1", keywords upper cased,
--                literals ('P', 'G', 'N', 'R') moved to named constants.
--  28  FEATURE  Unexpected errors caught in the CATCH block are written to dbo.Niv_Error_Log
--                (trace_id = requestId, procedure name, error number, message, line, created_on).
--                The insert runs AFTER the rollback and inside its own TRY / CATCH, so a logging
--                failure can never break the response. Parameters are never logged.
--  29  FEATURE  The three 403 outcomes that shared the code ACTION_NOT_ALLOWED now have unique
--                machine readable codes: VENDOR_NOT_ACTIVE, VENDOR_KYC_INCOMPLETE and
--                STAFF_NOT_ACTIVE, so the client can react to each one (see change #20).
--  30  BUG       Error 4083 ("The connection was recovered and rowcount in the first query is not
--                available") was raised by "IF @@ROWCOUNT = 0" after the session UPDATE, which
--                turned a successful OTP verification into HTTP 500 and rolled everything back.
--                The check no longer reads @@ROWCOUNT: the UPDATE uses OUTPUT ... INTO
--                @UpdatedSessions and the code tests whether that table variable has a row.
--  31  BUG       dbo.usp_verify_otp_guard returns a result set (is_valid, message). It was sent
--                to the caller ahead of response_json, which breaks clients that read the first
--                result set. The call is now "INSERT INTO @GuardResult EXEC ...", which swallows
--                the grid. The @is_valid OUTPUT parameter is still used; the captured row is only
--                a fallback when the OUTPUT parameter comes back NULL.
--
-- Recommendations (not changed here because they affect other objects):
--   R1. Do not hard code the pass phrase; use a SQL Server symmetric key or a secrets store.
--   R2. Store a SHA2_256 hash of the session token in an indexed column. The current lookup
--       decrypts every active session row (full scan, not sargable). The same applies to the
--       exact-session filter in the UPDATE (#26); resolving the session primary key in 7.1 and
--       updating by that key would remove the second scan.
--   R3. @ttl_seconds = 3000 means 50 minutes. Confirm this is intended (300 = 5 minutes is typical).
--   R4. Store dates as UTC (SYSUTCDATETIME) in new tables; GETDATE() is kept for consistency.
--   R5. DONE in change #28. Consider a retention job for dbo.Niv_Error_Log and an index on
--       (trace_id) and (created_on) so support can find a request quickly.
--   R6. The refresh token is a long-lived credential: return it over HTTPS only and exclude the
--       response_json column from application logs / proc-level tracing.
--   R7. If error 4083 keeps appearing, check the client / driver for connection resiliency
--       (idle connection recovery) settings; the procedure no longer depends on @@ROWCOUNT.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Vendor_Login_Verification]
    @session_token VARCHAR(MAX),
    @ipadd         VARCHAR(500),
    @dinfo         VARCHAR(500),
    @otp           VARCHAR(20)
AS
BEGIN
    -- Suppress "rows affected" messages so they do not interfere with the result set.
    SET NOCOUNT ON;
    -- Any run-time error dooms the transaction; the CATCH block then rolls it back.
    SET XACT_ABORT ON;
    ---------------------------------------------------------------------------
    -- 1. Constants (single place to change business settings)
    ---------------------------------------------------------------------------
    DECLARE @PassPhrase               VARCHAR(100) = 'KTS';   -- See recommendation R1
    DECLARE @OtpType                  VARCHAR(50)  = 'GL';    -- OTP type: guard login
    DECLARE @OtpIdentifier            VARCHAR(500) = 'M';     -- OTP channel: mobile
    DECLARE @OtpTtlSeconds            INT          = 3000;    -- OTP validity for regenerated OTPs (see R3)
    DECLARE @MaxOtpAttempts           INT          = 3;       -- Locked when attempts > this value
    DECLARE @SessionDays              INT          = 10;      -- Session validity in days
    DECLARE @SessionActiveFlag        CHAR(1)      = 'P';     -- NIV_Vendor_Sessions.isactive
    DECLARE @MpinActiveFlag           CHAR(1)      = 'P';     -- NIV_Vendor_MPIN_Details.isactive
    DECLARE @SocietyActiveFlag        CHAR(1)      = 'A';     -- Niv_Society_Registrations.isactive
    DECLARE @VendorContractPending    CHAR(1)      = 'P';     -- Niv_Vendor.contract_status = pending
    DECLARE @GuardUserType            CHAR(1)      = 'G';     -- KYC user_type / staff_type = guard
    DECLARE @KycDocumentInactiveFlag  CHAR(1)      = 'N';     -- NIV_Vendor_KYC_Documents.is_active = no
    DECLARE @KycPendingStatus         CHAR(1)      = 'P';     -- KYC status: pending
    DECLARE @KycRejectedStatus        CHAR(1)      = 'R';     -- KYC status: rejected
    DECLARE @StaffPendingStatus       CHAR(1)      = 'P';     -- Niv_Staff_Details.status: pending
    DECLARE @StaffInactiveStatus      CHAR(1)      = 'N';     -- Niv_Staff_Details.status: not active
    ---------------------------------------------------------------------------
    -- 2. Response variables (the envelope is built once, at the very end)
    ---------------------------------------------------------------------------
    DECLARE @StatusCode   INT              = NULL;    -- NULL = no outcome yet, processing continues
    DECLARE @ErrorCode    VARCHAR(50)      = NULL;    -- Machine readable code (client logic)
    DECLARE @ErrorField   VARCHAR(50)      = NULL;    -- Offending parameter, when applicable
    DECLARE @Message      NVARCHAR(500)    = NULL;    -- Human readable message
    DECLARE @DataJson     NVARCHAR(MAX)    = NULL;    -- Payload for successful / informational outcomes
    DECLARE @ErrorJson    NVARCHAR(MAX)    = NULL;    -- Error object built from @ErrorCode / @ErrorField
    DECLARE @Response     NVARCHAR(MAX)    = NULL;    -- Final JSON document
    DECLARE @RequestId    UNIQUEIDENTIFIER = NEWID(); -- Correlation id returned to the client; also trace_id in Niv_Error_Log
    ---------------------------------------------------------------------------
    -- 3. Working variables
    ---------------------------------------------------------------------------
    DECLARE @Now                   DATETIME      = GETDATE();   -- See recommendation R4
    DECLARE @ExpiresOn             DATETIME;
    DECLARE @VendorId              BIGINT;
    DECLARE @SocId                 BIGINT;
    DECLARE @MpinId                BIGINT;
    DECLARE @OtpId                 BIGINT;
    DECLARE @OtpAttempts           INT;
    DECLARE @OtpIsUsed             BIT;
    DECLARE @OtpExpiresAt          DATETIME;
    DECLARE @NewOtp                VARCHAR(20);
    DECLARE @IsOtpValid            BIT           = 0;
    DECLARE @PlainRefreshToken     VARCHAR(500);                -- returned in data.refreshToken on HTTP 200 only
    DECLARE @EncryptedRefreshToken VARBINARY(MAX);
    -- Captures the result set returned by dbo.usp_verify_otp_guard (change #31).
    DECLARE @GuardResult TABLE
    (
        is_valid INT,
        message  NVARCHAR(4000)
    );
    -- Receives the rows touched by the session UPDATE; replaces @@ROWCOUNT (change #30).
    DECLARE @UpdatedSessions TABLE
    (
        Vendorid BIGINT
    );
    -- IP validation helpers
    DECLARE @IsValidIP             BIT           = 0;
    DECLARE @ColonCount            INT           = 0;
    DECLARE @DblColonCount         INT;
    DECLARE @V6Left                VARCHAR(500);
    DECLARE @V6Right               VARCHAR(500);
    DECLARE @V6Pos                 INT;
    -- Error details captured by the CATCH block (written to dbo.Niv_Error_Log, never sent to the client)
    DECLARE @ErrNumber             INT;
    DECLARE @ErrSeverity           INT;
    DECLARE @ErrState              INT;
    DECLARE @ErrLine               INT;
    DECLARE @ErrMessage            NVARCHAR(4000);
    DECLARE @ProcedureName         NVARCHAR(200);
    BEGIN TRY
        -----------------------------------------------------------------------
        -- 4. Normalize the input: NULL -> empty string, trim both sides
        -----------------------------------------------------------------------
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd,         '')));
        SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo,         '')));
        SET @otp           = LTRIM(RTRIM(ISNULL(@otp,           '')));
        -----------------------------------------------------------------------
        -- 5. Required parameter validation (HTTP 400)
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
        -- 6. IP address validation, IPv4 / IPv6 (HTTP 400)
        --    Requires database compatibility level >= 130 (STRING_SPLIT).
        --    IPv4-mapped IPv6 (e.g. ::ffff:1.2.3.4) is intentionally NOT accepted.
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
                    -- compressed.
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
        -- 7. Business processing. One transaction covers every read-for-update
        --    and write below. It is committed on every handled outcome so that
        --    attempt counters written by the OTP guard are never lost, and it is
        --    rolled back only by the CATCH block.
        -----------------------------------------------------------------------
        IF @StatusCode IS NULL
        BEGIN
            BEGIN TRANSACTION;
            -------------------------------------------------------------------
            -- 7.1 Resolve vendor and society from the active session (HTTP 401)
            --     The token is stored encrypted, so it is decrypted for comparison
            --     (see recommendation R2). Expired sessions are rejected (see A3).
            -------------------------------------------------------------------
            SELECT TOP (1)
                   @VendorId = s.Vendorid,
                   @SocId    = s.soc_id
            FROM   dbo.NIV_Vendor_Sessions AS s
            WHERE  s.isactive = @SessionActiveFlag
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
            -- 7.2.1 Vendor eligibility (HTTP 403). The whole block is guarded so
            --       it can never overwrite an earlier outcome (see change #24).
            --       The checks run in a fixed order; the first failure wins.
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
                    SET @Message    = N'Vendor is not in active state.';
                END
            END
            -------------------------------------------------------------------
            -- 7.3 Load MPIN (if already created) and the latest OTP record
            --     UPDLOCK stops two parallel requests from verifying the same OTP.
            -------------------------------------------------------------------
            IF @StatusCode IS NULL
            BEGIN
                SELECT TOP (1)
                       @MpinId = m.vendor_mpin_id
                FROM   dbo.NIV_Vendor_MPIN_Details AS m
                WHERE  m.vendorid = @VendorId
                  AND  m.isactive = 'A';
                SELECT TOP (1)
                       @OtpId        = o.otp_id,
                       @OtpAttempts  = ISNULL(o.attempts, 0),
                       @OtpIsUsed    = ISNULL(o.is_used, 0),
                       @OtpExpiresAt = o.expires_at
                FROM   dbo.NIV_Guard_Otp_Verifications AS o WITH (UPDLOCK, ROWLOCK)
                WHERE  o.vendor_id  = @VendorId
                  AND  o.otp_type   = @OtpType
                  AND  o.identifier = @OtpIdentifier
                ORDER BY o.otp_id DESC;                      -- latest OTP wins
            END
            -------------------------------------------------------------------
            -- 7.4 Evaluate the OTP record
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
                                              CASE WHEN @MpinId IS NULL THEN 'CREATE_MPIN' ELSE 'LOGIN' END AS nextStep
                                       FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
                    SET @Message    = CASE WHEN @MpinId IS NULL
                                           THEN N'OTP has already been verified. Please create your MPIN to continue.'
                                           ELSE N'OTP has already been verified and MPIN is created. Please proceed to login.'
                                      END;
                END
                ELSE IF @OtpAttempts > @MaxOtpAttempts
                BEGIN
                    -- Too many attempts / resends (HTTP 423). No new OTP is issued here;
                    -- unlocking is decided by the OTP guard (see assumption A2).
                    SET @StatusCode = 423;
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
                    -- expired: let the guard verify the value (see A1).
                    -- The guard also returns a (is_valid, message) result set;
                    -- INSERT ... EXEC captures it so it never reaches the caller
                    -- (change #31). The @is_valid OUTPUT parameter is still used.
                    -----------------------------------------------------------
                    DELETE FROM @GuardResult;
                    INSERT INTO @GuardResult (is_valid, message)
                    EXEC dbo.usp_verify_otp_guard
                         @vendor_id  = @VendorId,
                         @identifier = @OtpIdentifier,
                         @otp_type   = @OtpType,
                         @otp        = @otp,
                         @is_valid   = @IsOtpValid OUTPUT;
                    -- Fallback: use the captured row if the OUTPUT parameter came back NULL.
                    IF @IsOtpValid IS NULL
                    BEGIN
                        SELECT TOP (1) @IsOtpValid = CAST(g.is_valid AS BIT)
                        FROM   @GuardResult AS g;
                    END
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
                        -- @PlainRefreshToken is kept until the response is built
                        -- (it is returned in data.refreshToken) and cleared in
                        -- section 8.
                        -------------------------------------------------------
                        SET @PlainRefreshToken     = CONCAT(@VendorId, '_refresh_', CONVERT(VARCHAR(64), CRYPT_GEN_RANDOM(32), 2));
                        SET @EncryptedRefreshToken = ENCRYPTBYPASSPHRASE(@PassPhrase, @PlainRefreshToken);
                        SET @ExpiresOn             = DATEADD(DAY, @SessionDays, @Now);
                        -- Only the session that was presented is refreshed (see #26). It is matched
                        -- on either token column, exactly as in 7.1 (see A5).
                        -- OUTPUT ... INTO records the touched rows, so @@ROWCOUNT is not needed
                        -- (change #30, error 4083).
                        DELETE FROM @UpdatedSessions;
                        UPDATE dbo.NIV_Vendor_Sessions WITH (ROWLOCK)
                        SET    refresh_token   = @EncryptedRefreshToken,
                               device_info     = @dinfo,
                               ipaddress       = @ipadd,
                               lastactivity_On = @Now,
                               expires_on      = @ExpiresOn
                        OUTPUT inserted.Vendorid INTO @UpdatedSessions (Vendorid)
                        WHERE  Vendorid = @VendorId
                          AND  soc_id   = @SocId
                          AND  isactive = @SessionActiveFlag
                          AND  (
                                   CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, refresh_token)) = @session_token
                                   OR
                                   CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, session_token)) = @session_token
                               );
                        -- The session was found a moment ago; if nothing was updated something
                        -- is wrong, so raise an error and let the CATCH block roll back and log it.
                        IF NOT EXISTS (SELECT 1 FROM @UpdatedSessions)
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
            -- Every handled outcome ends here; unexpected errors jump to CATCH instead.
            COMMIT TRANSACTION;
        END
    END TRY
    BEGIN CATCH
        -- Undo everything done inside the transaction (XACT_STATE() is -1 when doomed).
        IF XACT_STATE() <> 0
        BEGIN
            ROLLBACK TRANSACTION;
        END
        -- Capture the technical details for logging only.
        SET @ErrNumber     = ERROR_NUMBER();
        SET @ErrSeverity   = ERROR_SEVERITY();
        SET @ErrState      = ERROR_STATE();
        SET @ErrLine       = ERROR_LINE();
        SET @ErrMessage    = ERROR_MESSAGE();
        SET @ProcedureName = QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
        -- Persist the error AFTER the rollback so the log row survives (see change #28).
        -- This has its own TRY / CATCH: if logging itself fails, the failure is swallowed
        -- so the caller still receives a clean HTTP 500 envelope.
        -- Input parameters are intentionally NOT logged (they are credentials).
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id,   procedure_name,  error_number, error_message, error_line, created_on)
            VALUES (@RequestId, @ProcedureName,  @ErrNumber,   @ErrMessage,   @ErrLine,  GETDATE());
        END TRY
        BEGIN CATCH
            -- Nothing more can be done here; do not raise a second error.
            SET @ErrMessage = @ErrMessage;
        END CATCH
        -- Never expose internal error text to the client; the requestId is enough for support
        -- (it equals trace_id in dbo.Niv_Error_Log).
        -- The rolled-back refresh token must not be returned, so it is discarded here.
        SET @StatusCode        = 500;
        SET @ErrorCode         = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField        = NULL;
        SET @DataJson          = NULL;
        SET @PlainRefreshToken = NULL;
        SET @Message           = N'An unexpected error occurred. Please try again later or contact support with the request id.';
    END CATCH
    ---------------------------------------------------------------------------
    -- 8. Build and return the JSON response (single exit point)
    ---------------------------------------------------------------------------
    -- Error object: only present when there is an error code.
    IF @ErrorCode IS NOT NULL
    BEGIN
        SET @ErrorJson = (SELECT @ErrorCode  AS code,
                                 @ErrorField AS field
                          FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES);
    END
    SET @Response = (SELECT CAST(CASE WHEN @StatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS success,
                            @StatusCode                          AS statusCode,
                            @Message                             AS message,
                            JSON_QUERY(@DataJson)                AS data,     -- null when there is no payload
                            JSON_QUERY(@ErrorJson)               AS error,    -- null on success
                            CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z' AS [meta.timestamp],
                            CAST(@RequestId AS VARCHAR(36))      AS [meta.requestId]
                     FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES);
    -- The response is built; do not keep the clear text refresh token in memory.
    SET @PlainRefreshToken = NULL;
    SET @DataJson          = NULL;
    SELECT @Response AS response_json;
END
GO
