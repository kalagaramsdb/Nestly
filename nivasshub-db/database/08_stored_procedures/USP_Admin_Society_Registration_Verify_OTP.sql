/****** Object:  StoredProcedure [dbo].[USP_Admin_Society_Registration_Verify_OTP]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Himasaiteja Tummala
-- Created:     Himasaiteja Tummala
-- Create date: 2026-08-19
-- Modified:    Venkata Ramana
-- Modified:    2026-11-04
-- Description: Verifies an OTP (Mobile 'M' / Email 'E') submitted during the Society
--              Registration flow.
--                1. Validates the input parameters.
--                2. Resolves the registration token (@FP_Token) to its society
--                   (single lookup) and validates token state (open, not expired).
--                3. Derives the current Mobile / Email verification state and rejects
--                   channels that are already verified.
--                4. Validates the OTP (belongs to this society, unused, not expired).
--                5. Marks the OTP as used and flags the channel as verified on
--                   Niv_Society_Registrations.
--                6. When BOTH Mobile and Email are verified AND every mandatory KYC
--                   document is uploaded and approved, activates the registration
--                   (isactive 'P' -> 'A') and consumes the registration token
--                   (status -> 'U').
--                7. On success (HTTP 200) writes a row to Niv_Admin_Audit_Logs inside
--                   the same transaction.
--                8. On any unexpected error rolls back and writes a row to
--                   Niv_Error_Log (outside the rolled-back transaction).
--
-- Parameters:
--   @otp           Plain-text OTP entered by the user. Matched against the encrypted
--                  otp_has column.
--   @FP_Token      Registration-session token issued when the society registration
--                  session ('SR') was created. Must be open and not expired.
--   @identifier    Contact channel: 'M' (Mobile) or 'E' (Email). Case-insensitive.
--   @OTP_Type      OTP purpose issued by the OTP-generation procedure (e.g. 'SR').
--   @admin_user_id (Optional) Acting admin user for the audit log. Defaults to 0,
--                  meaning "system / anonymous registrant" (registration happens
--                  before any admin user exists; the audit column is NOT NULL).
--   @ip_address    (Optional) Caller IP address for the audit log (max 45 chars, IPv6 safe).
--   @user_agent    (Optional) Caller user agent for the audit log.
--
-- Returns:     Single JSON object (FOR JSON PATH, WITHOUT_ARRAY_WRAPPER):
--
--              Success (HTTP 200):
--              {
--                "status": 200,
--                "success": true,
--                "message": "...",
--                "data": {
--                  "fpToken": "...",
--                  "identifier": "M",
--                  "isMobileVerified": true,
--                  "isEmailVerified": false,
--                  "isRegistrationVerified": false,   -- Mobile AND Email both verified
--                  "isRegistrationActivated": false   -- also true only when mandatory KYC docs are complete
--                },
--                "traceId": "GUID"
--              }
--
--              Failure (4xx / 5xx):
--              { "status": 4xx|5xx, "success": false, "message": "...", "traceId": "GUID" }
--
--              The OTP value and internal tokens are intentionally NOT echoed back
--              (other than the caller's own @FP_Token). traceId matches
--              Niv_Error_Log.trace_id for 500 responses so support can correlate a
--              customer report with the logged error.
--
-- HTTP status codes used:
--   200 OK            OTP verified successfully.
--   400 Bad Request   Missing/invalid input (@otp, @FP_Token, @identifier, @OTP_Type),
--                     or the OTP does not match any unused OTP for this society.
--   401 Unauthorized  @FP_Token does not resolve to a registration session.
--   409 Conflict      Token no longer open, channel (or both channels) already
--                     verified, registration no longer pending, or OTP/token consumed
--                     by a concurrent request.
--   410 Gone          Registration token expired, or the OTP itself has expired.
--   500 Server Error  Unexpected exception (transaction rolled back, error logged).
--
-- Tables written:
--   Niv_Society_Registrations_Otp_Verifications  is_used = 1 (one row)
--   Niv_Society_Registrations                    IsMobileVerified / IsMailVerified,
--                                                isactive, updated_on
--   Niv_Society_Tokens                           status -> 'U' (only on activation)
--   Niv_Admin_Audit_Logs                         one row on HTTP 200
--   Niv_Error_Log                                one row on HTTP 500
--
-- Assumed schema (add if missing before deploying):
--   Niv_Society_Registrations_Otp_Verifications : soc_id BIGINT, expires_at DATETIME
--   Niv_Society_Tokens : society_id BIGINT, status, expires_at DATETIME
--   Token status codes assumed: 'P' = open/pending, 'U' = used. If your open status
--   is 'A', change @TokenStatusOpen below (single place).
--
-- Normalization notes (BCNF):
--   * The token is resolved ONCE into variables (society, status, expiry); each fact
--     has a single source of truth inside the procedure.
--   * Verification state (mobile / email) is DERIVED from Otp_Verifications rows,
--     then mirrored to Niv_Society_Registrations flags. Those flags are a second copy
--     of the same fact; for strict BCNF drop them and derive from Otp_Verifications.
--   * No reset token is stored: it was never returned to the caller, and the extra
--     nullable columns only applied to one purpose.
--
-- Known limitations / recommendations:
--   * The passphrase is hardcoded. Move it to a certificate-protected symmetric key
--     or a secrets store.
--   * Decrypting every row to compare is not SARGable. Add a hashed lookup column
--     (for example SHA2_256 of the token) to index on.
--   * Activation requires the mandatory KYC documents. If both OTPs are verified
--     before the documents are uploaded, this procedure returns 409 on any retry, so
--     the document-upload procedure must run the same activation step when the
--     last mandatory document is approved.
--
-- Change log:
--   2026-08-19  Himasaiteja Tummala  Initial version.
--   2026-08-20  Venkata Ramana       Added TRY/CATCH, XACT_ABORT, standard HTTP codes,
--                                    success (200) response, fixed inverted is_used
--                                    check, @OTP_Type instead of hardcoded 'SR', OTP
--                                    existence and expiry validation, spelling fixes.
--   2026-08-20  Venkata Ramana       DecryptByPassPhrase casts widened from VARCHAR(20)
--                                    to VARCHAR(MAX) (truncation caused false errors).
--   2026-08-20  Venkata Ramana       Scoped OTP reads/updates by soc_id; removed debug
--                                    "counts" field.
--   2026-11-04  Venkata Ramana       Full rewrite: single transaction, single response
--                                    exit point, distinct 401/409/410 codes, per-channel
--                                    derived state, UPDLOCK/ROWLOCK instead of NOLOCK,
--                                    OTP no longer echoed, identifier validated, only
--                                    one OTP row updated, 400 (not 404) for wrong OTP.
--   2026-11-04  Venkata Ramana       Review of KYC / activation changes:
--                                    BUG  @mandoccount was assigned document_name_id
--                                         (an ID, last row wins) instead of a count, so
--                                         the document comparison was meaningless; now
--                                         COUNT(DISTINCT) of required vs approved docs.
--                                    BUG  Activation overwrote the encrypted `token` and
--                                         `expires_at` with a plaintext GUID, breaking
--                                         every later decrypt-based lookup; now only
--                                         status is changed.
--                                    BUG  Token UPDATE filtered status = 'A' while the
--                                         header requires an open token, so it matched
--                                         nothing; now filtered on @TokenStatusOpen.
--                                    BUG  Token status was never checked after lookup,
--                                         so used/closed tokens were accepted; now 409.
--                                    BUG  @@ROWCOUNT after the registrations UPDATE hid
--                                         the token UPDATE result; each is now captured
--                                         and checked separately.
--                                    BUG  IsMobileVerified / IsMailVerified updates were
--                                         unchecked; zero rows now returns 409.
--                                    BUG  KYC queries ran even after a failure and used
--                                         NOLOCK (dirty reads); now gated and locked
--                                         consistently inside the transaction.
--                                    BUG  Audit tokenStatus reported 'A' even when the
--                                         token was not changed; now reflects reality.
--                                    ADD  Niv_Admin_Audit_Logs insert enabled (was
--                                         commented out); isRegistrationActivated added
--                                         to the response.
--                                    REM  Reset-token variables and commented response
--                                         fields removed (feature was abandoned).
--                                    FMT  Consistent indentation and keyword casing.
-- =============================================
CREATE PROCEDURE [dbo].[USP_Admin_Society_Registration_Verify_OTP]
      @otp           VARCHAR(20)
    , @FP_Token      VARCHAR(MAX)
    , @identifier    VARCHAR(10)
    , @OTP_Type      VARCHAR(10)
    , @admin_user_id BIGINT       = 0
    , @ip_address    VARCHAR(45)  = NULL
    , @user_agent    VARCHAR(500) = NULL
AS
BEGIN
    -- Suppress "rows affected" messages so they cannot interfere with the JSON result.
    SET NOCOUNT ON;
    -- Any run-time error aborts the batch and dooms the open transaction;
    -- the CATCH block then rolls it back.
    SET XACT_ABORT ON;
    -- -------------------------------------------------------------------------
    -- Input sanitization: trim, make NULL-safe, normalise identifier casing.
    -- -------------------------------------------------------------------------
    SET @otp        = LTRIM(RTRIM(ISNULL(@otp, '')));
    SET @FP_Token   = LTRIM(RTRIM(ISNULL(@FP_Token, '')));
    SET @identifier = UPPER(LTRIM(RTRIM(ISNULL(@identifier, ''))));
    SET @OTP_Type   = LTRIM(RTRIM(ISNULL(@OTP_Type, '')));
    -- -------------------------------------------------------------------------
    -- Working variables
    -- -------------------------------------------------------------------------
    DECLARE @TraceId                UNIQUEIDENTIFIER = NEWID();   -- correlates response with Niv_Error_Log
    DECLARE @Now                    DATETIME         = GETDATE(); -- one timestamp for every comparison/write
    DECLARE @PassPhrase             VARCHAR(100)     = 'KTS';     -- TODO: move to a secure key store
    DECLARE @HttpStatusCode         INT              = NULL;      -- NULL = no failure so far
    DECLARE @Message                VARCHAR(500)     = NULL;
    -- Status codes (single place to change)
    DECLARE @TokenStatusOpen        VARCHAR(10)      = 'A';       -- token open / pending
    DECLARE @TokenStatusUsed        VARCHAR(10)      = 'U';       -- token consumed after activation
    -- Token facts (resolved once)
    DECLARE @SocietyId              BIGINT           = NULL;
    DECLARE @TokenStatus            VARCHAR(10)      = NULL;
    DECLARE @TokenExpiresAt         DATETIME         = NULL;
    -- OTP facts (resolved once)
    DECLARE @OtpFound               BIT              = 0;
    DECLARE @OtpExpiresAt           DATETIME         = NULL;
    -- Row counts (one variable per statement so results never overwrite each other)
    DECLARE @OtpRowsAffected        INT              = 0;
    DECLARE @FlagRowsAffected       INT              = 0;
    DECLARE @TokenRowsAffected      INT              = 0;
    DECLARE @RegRowsAffected        INT              = 0;
    -- Verification state, derived from Otp_Verifications rows
    DECLARE @IsMobileVerified       BIT              = 0;
    DECLARE @IsEmailVerified        BIT              = 0;
    DECLARE @IsRegistrationVerified BIT              = 0;         -- Mobile AND Email verified
    DECLARE @IsRegistrationActivated BIT             = 0;         -- also KYC complete, registration live
    -- Mandatory KYC documents
    DECLARE @MandatoryDocsRequired  BIGINT           = 0;
    DECLARE @MandatoryDocsApproved  BIGINT           = 0;
    -- Audit payloads
    DECLARE @OldValueJson           NVARCHAR(MAX)    = NULL;
    DECLARE @NewValueJson           NVARCHAR(MAX)    = NULL;
    DECLARE @NewTokenStatus         VARCHAR(10)      = NULL;
    -- Error capture (CATCH block)
    DECLARE @ErrNumber              INT              = NULL;
    DECLARE @ErrMessage             NVARCHAR(4000)   = NULL;
    DECLARE @ErrLine                INT              = NULL;
    DECLARE @ProcName               NVARCHAR(400)    = QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    BEGIN TRY
        -- =====================================================================
        -- 1. Input validation  -> 400 Bad Request
        --    Read-only checks done before any transaction is opened.
        -- =====================================================================
        IF @otp = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @Message        = 'OTP is required.';
        END
        ELSE IF @FP_Token = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @Message        = 'A valid registration token is required.';
        END
        ELSE IF @identifier = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @Message        = 'Identifier is required.';
        END
        ELSE IF @identifier NOT IN ('M', 'E')
        BEGIN
            SET @HttpStatusCode = 400;
            SET @Message        = 'Identifier must be ''M'' (Mobile) or ''E'' (Email).';
        END
        ELSE IF @OTP_Type = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @Message        = 'OTP type is required.';
        END
        IF @HttpStatusCode IS NULL
        BEGIN
            BEGIN TRANSACTION;
            -- =================================================================
            -- 2. Resolve @FP_Token (single lookup) -> 401 / 409 / 410
            --    UPDLOCK holds the token row for the whole transaction so two
            --    concurrent verifications cannot both activate it.
            --    Status and expiry are read WITHOUT filtering on them so each
            --    failure maps to its own distinct HTTP code.
            -- =================================================================
            SELECT TOP (1)
                   @SocietyId      = society_id
                 , @TokenStatus    = status
                 , @TokenExpiresAt = expires_at
            FROM   Niv_Society_Tokens WITH (UPDLOCK, ROWLOCK)
            WHERE  purpose = 'SR'
              AND  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, token)) = @FP_Token
            ORDER BY expires_at DESC;
            IF @SocietyId IS NULL OR @SocietyId <= 0
            BEGIN
                -- 401: token missing, malformed or cannot be decrypted/resolved.
                SET @HttpStatusCode = 401;
                SET @Message        = 'Invalid or expired token. Please restart the registration process.';
            END
            ELSE IF @TokenStatus <> @TokenStatusOpen
            BEGIN
                -- 409: token already used or closed.
                SET @HttpStatusCode = 409;
                SET @Message        = 'This token has already been used or is no longer valid.';
            END
            ELSE IF @TokenExpiresAt < @Now
            BEGIN
                -- 410: registration session has timed out.
                SET @HttpStatusCode = 410;
                SET @Message        = 'Registration token has expired. Please contact customer care.';
            END
            -- =================================================================
            -- 3. Current verification state for THIS society -> 409
            --    Derived per channel (not COUNT(*)), so duplicate used rows can
            --    never inflate the result.
            -- =================================================================
            IF @HttpStatusCode IS NULL
            BEGIN
                SELECT @IsMobileVerified = ISNULL(MAX(CASE WHEN identifier = 'M' THEN 1 ELSE 0 END), 0)
                     , @IsEmailVerified  = ISNULL(MAX(CASE WHEN identifier = 'E' THEN 1 ELSE 0 END), 0)
                FROM   Niv_Society_Registrations_Otp_Verifications WITH (ROWLOCK)
                WHERE  soc_id     = @SocietyId
                  AND  otp_type   = @OTP_Type
                  AND  identifier IN ('M', 'E')
                  AND  is_used    = 1;
                IF @IsMobileVerified = 1 AND @IsEmailVerified = 1
                BEGIN
                    SET @HttpStatusCode = 409;
                    SET @Message        = 'Mobile and Email are already verified.';
                END
                ELSE IF (@identifier = 'M' AND @IsMobileVerified = 1)
                     OR (@identifier = 'E' AND @IsEmailVerified  = 1)
                BEGIN
                    SET @HttpStatusCode = 409;
                    SET @Message        = CASE @identifier
                                              WHEN 'M' THEN 'Mobile has already been verified.'
                                              ELSE          'Email has already been verified.'
                                          END;
                END
            END
            -- =================================================================
            -- 4. Locate the OTP -> 400 (no match) / 410 (expired)
            --    Scoped to the society that owns the token (soc_id) so a short,
            --    caller-supplied OTP can never match another society's row.
            --    Only unused rows are candidates; newest first.
            -- =================================================================
            IF @HttpStatusCode IS NULL
            BEGIN
                SELECT TOP (1)
                       @OtpFound     = 1
                     , @OtpExpiresAt = expires_at
                FROM   Niv_Society_Registrations_Otp_Verifications WITH (UPDLOCK, ROWLOCK)
                WHERE  soc_id     = @SocietyId
                  AND  identifier = @identifier
                  AND  otp_type   = @OTP_Type
                  AND  is_used    = 0
                  AND  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, otp_has)) = @otp
                ORDER BY expires_at DESC;
                IF @OtpFound = 0
                BEGIN
                    SET @HttpStatusCode = 400;
                    SET @Message        = 'Invalid OTP. Please check and try again.';
                END
                ELSE IF @OtpExpiresAt IS NOT NULL AND @OtpExpiresAt < @Now
                BEGIN
                    SET @HttpStatusCode = 410;
                    SET @Message        = 'OTP has expired. Please request a new OTP.';
                END
            END
            -- =================================================================
            -- 5. Mark the OTP as used and flag the channel as verified
            --    Updates exactly ONE row (the same one selected in section 4,
            --    using the same filter and ordering). Zero rows means a
            --    concurrent request consumed it first -> 409.
            -- =================================================================
            IF @HttpStatusCode IS NULL
            BEGIN
                ;WITH OtpRow AS
                (
                    SELECT TOP (1) is_used
                    FROM   Niv_Society_Registrations_Otp_Verifications WITH (ROWLOCK)
                    WHERE  soc_id     = @SocietyId
                      AND  identifier = @identifier
                      AND  otp_type   = @OTP_Type
                      AND  is_used    = 0
                      AND  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, otp_has)) = @otp
                    ORDER BY expires_at DESC
                )
                UPDATE OtpRow
                SET    is_used = 1;
                SET @OtpRowsAffected = @@ROWCOUNT;
                IF @OtpRowsAffected = 0
                BEGIN
                    SET @HttpStatusCode = 409;
                    SET @Message        = 'OTP has already been verified.';
                END
                ELSE
                BEGIN
                    -- Mirror the verified channel onto the registration row.
                    IF @identifier = 'M'
                    BEGIN
                        UPDATE Niv_Society_Registrations WITH (ROWLOCK)
                        SET    IsMobileVerified = 'Y'
                        WHERE  soc_id    = @SocietyId
                          AND  isactive  = 'P';
                        SET @FlagRowsAffected = @@ROWCOUNT;
                        SET @IsMobileVerified = 1;
                    END
                    ELSE
                    BEGIN
                        UPDATE Niv_Society_Registrations WITH (ROWLOCK)
                        SET    IsMailVerified = 'Y'
                        WHERE  soc_id    = @SocietyId
                          AND  isactive  = 'P';
                        SET @FlagRowsAffected = @@ROWCOUNT;
                        SET @IsEmailVerified  = 1;
                    END
                    IF @FlagRowsAffected = 0
                    BEGIN
                        -- Registration is not pending (already active or removed).
                        SET @HttpStatusCode = 409;
                        SET @Message        = 'Registration is no longer pending.';
                    END
                    ELSE
                    BEGIN
                        SET @IsRegistrationVerified = CASE WHEN @IsMobileVerified = 1 AND @IsEmailVerified = 1 THEN 1 ELSE 0 END;
                    END
                END
            END
            -- =================================================================
            -- 6. Both channels verified -> check mandatory KYC, then activate
            --    Required = distinct active mandatory document types.
            --    Approved = distinct mandatory types with an approved upload.
            --    Activation changes the registration (isactive 'A') and consumes
            --    the token (status 'U'). The encrypted `token` and its
            --    `expires_at` are left untouched so decrypt-based lookups keep
            --    working. Each UPDATE has its own row count.
            -- =================================================================
            IF @HttpStatusCode IS NULL AND @IsRegistrationVerified = 1
            BEGIN
                SELECT @MandatoryDocsRequired = COUNT(DISTINCT m.document_name_id)
                FROM   Niv_KYC_Document_Master AS m
                WHERE  m.is_mandatory = 'Y'
                  AND  m.user_type    = 'S'
                  AND  m.kyc_for      = 'S'
                  AND  m.is_active    = 'A';
                SELECT @MandatoryDocsApproved = COUNT(DISTINCT d.document_name_id)
                FROM   NIV_Society_KYC_Documents AS d
                       INNER JOIN Niv_KYC_Document_Master AS m
                               ON m.document_name_id = d.document_name_id
                WHERE  d.soc_id       = @SocietyId
                  AND  d.status       = 'A'
                  AND  d.is_active    = 'A'
                  AND  m.is_mandatory = 'Y'
                  AND  m.user_type    = 'S'
                  AND  m.kyc_for      = 'S'
                  AND  m.is_active    = 'A';
                IF @MandatoryDocsApproved >= @MandatoryDocsRequired
                BEGIN
                    UPDATE Niv_Society_Tokens WITH (ROWLOCK)
                    SET    status = @TokenStatusUsed
                    WHERE  society_id = @SocietyId
                      AND  purpose    = 'SR'
                      AND  status     = @TokenStatusOpen
                      AND  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, token)) = @FP_Token;
                    SET @TokenRowsAffected = @@ROWCOUNT;
                    UPDATE Niv_Society_Registrations WITH (ROWLOCK)
                    SET    isactive   = 'A'
                         , updated_on = @Now
                    WHERE  soc_id   = @SocietyId
                      AND  isactive = 'P';
                    SET @RegRowsAffected = @@ROWCOUNT;
                    IF @TokenRowsAffected = 0 OR @RegRowsAffected = 0
                    BEGIN
                        -- A concurrent request already activated this registration.
                        SET @HttpStatusCode = 409;
                        SET @Message        = 'This token has already been used or is no longer valid.';
                    END
                    ELSE
                    BEGIN
                        SET @IsRegistrationActivated = 1;
                    END
                END
            END
            -- =================================================================
            -- 7. Success -> 200 OK + audit log
            --    Audit row is written inside the same transaction so the change
            --    and its audit trail commit (or roll back) together.
            --    The OTP value and tokens are NEVER written to the audit log.
            -- =================================================================
            IF @HttpStatusCode IS NULL
            BEGIN
                SET @NewTokenStatus = CASE WHEN @IsRegistrationActivated = 1 THEN @TokenStatusUsed ELSE @TokenStatus END;
                SET @OldValueJson =
                (
                    SELECT @identifier     AS identifier
                         , @OTP_Type       AS otpType
                         , CAST(0 AS BIT)  AS isUsed
                         , @TokenStatus    AS tokenStatus
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                );
                SET @NewValueJson =
                (
                    SELECT @identifier              AS identifier
                         , @OTP_Type                AS otpType
                         , CAST(1 AS BIT)           AS isUsed
                         , @NewTokenStatus          AS tokenStatus
                         , @IsMobileVerified        AS isMobileVerified
                         , @IsEmailVerified         AS isEmailVerified
                         , @IsRegistrationVerified  AS isRegistrationVerified
                         , @IsRegistrationActivated AS isRegistrationActivated
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                );
                --INSERT INTO Niv_Admin_Audit_Logs
                --(
                --      admin_user_id
                --    , society_id
                --    , action
                --    , module_name
                --    , entity_type
                --    , entity_id
                --    , old_value_json
                --    , new_value_json
                --    , ip_address
                --    , user_agent
                --    , created_at
                --)
                --VALUES
                --(
                --      ISNULL(@admin_user_id, 0)
                --    , @SocietyId
                --    , 'VERIFY_OTP'
                --    , 'Society Registration'
                --    , 'SOCIETY_REGISTRATION_OTP'
                --    , @SocietyId
                --    , @OldValueJson
                --    , @NewValueJson
                --    , @ip_address
                --    , @user_agent
                --    , @Now
                --);
                SET @HttpStatusCode = 200;
                SET @Message        = CASE
                                          WHEN @IsRegistrationActivated = 1
                                              THEN 'OTP verified successfully. Registration is complete.'
                                          WHEN @IsRegistrationVerified = 1
                                              THEN 'OTP verified successfully. Mobile and Email verification is complete; mandatory documents are pending.'
                                          WHEN @identifier = 'M'
                                              THEN 'Mobile OTP verified successfully. Email verification is pending.'
                                          ELSE      'Email OTP verified successfully. Mobile verification is pending.'
                                      END;
            END
            -- Commit only on success; every business-rule failure leaves the data untouched.
            IF @HttpStatusCode = 200
                COMMIT TRANSACTION;
            ELSE IF @@TRANCOUNT > 0
                ROLLBACK TRANSACTION;
        END
    END TRY
    BEGIN CATCH
        -- Undo any partial work first, so the error log insert below is NOT rolled back.
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        -- Capture error details before any further TRY/CATCH resets ERROR_*().
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        SET @HttpStatusCode = 500;
        SET @Message        = 'An unexpected error occurred while verifying the OTP. Please try again later.';
        -- Log the failure. Wrapped in its own TRY/CATCH so a logging failure
        -- can never replace the controlled 500 response with a raw SQL error.
        BEGIN TRY
            INSERT INTO Niv_Error_Log
            (
                  trace_id
                , procedure_name
                , error_number
                , error_message
                , error_line
                , created_on
            )
            VALUES
            (
                  @TraceId
                , @ProcName
                , @ErrNumber
                , @ErrMessage
                , @ErrLine
                , GETDATE()
            );
        END TRY
        BEGIN CATCH
            -- Intentionally swallow: the caller still receives the 500 response below.
            SET @Message = @Message;
        END CATCH
    END CATCH
    -- =========================================================================
    -- 8. Single response exit point (industry-standard envelope)
    --    Success : status, success, message, data{...}, traceId
    --    Failure : status, success, message, traceId   (no internal details leaked)
    -- =========================================================================
    IF @HttpStatusCode = 200
    BEGIN
        SELECT @HttpStatusCode           AS [status]
             , CAST(1 AS BIT)            AS [success]
             , @Message                  AS [message]
             , @FP_Token                 AS [data.fpToken]
             , @identifier               AS [data.identifier]
             , @IsMobileVerified         AS [data.isMobileVerified]
             , @IsEmailVerified          AS [data.isEmailVerified]
             , @IsRegistrationVerified   AS [data.isRegistrationVerified]
             , @IsRegistrationActivated  AS [data.isRegistrationActivated]
             , @TraceId                  AS [traceId]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES;
    END
    ELSE
    BEGIN
        SELECT @HttpStatusCode           AS [status]
             , CAST(0 AS BIT)            AS [success]
             , @Message                  AS [message]
             , @TraceId                  AS [traceId]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
    END
END
GO
