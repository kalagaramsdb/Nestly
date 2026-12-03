/****** Object:  StoredProcedure [dbo].[usp_ResendOTP]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================================================
-- Object Name   : dbo.usp_ResendOTP
-- Author        : Himasaiteja Tummala
-- Created By    : Himasaiteja Tummala
-- Create Date   : 22-Sep-2026
-- Modified By   : Venkata Ramana
-- Modified Date : 22-Sep-2026
-- Description   : Resends an OTP (One-Time Password) for a given user when an
--                 active OTP record exists for the supplied otp_type ('UR').
--                 Decrypts the incoming UID (encrypted using passphrase
--                 'KTS'), validates business rules (usage status, cooldown
--                 period), generates a fresh plain-text OTP via
--                 dbo.UFN_GenerateOtp(6), encrypts and persists it, and
--                 returns the plain OTP + new expiry in a JSON response
--                 carrying an HTTP-style status code.
--
--                 If the resend limit has already been reached on the
--                 existing record, the procedure does NOT error out. It
--                 instead inserts a brand new OTP record (fresh resend
--                 counter) for the same user/type, generates a new OTP for
--                 it, and returns that in the response.
--
-- Parameters    : @UID_Enc               - Encrypted user_id (VARBINARY)
--                 @OTPType               - otp_type to match, default 'UR'
--                 @MaxResendLimit        - Max resends on one record before
--                                          a fresh record is started, default 5
--                 @ResendCooldownSeconds - Min gap between OTP sends, default 30
--                 @OTPValidityMinutes    - New OTP validity window, default 15
--
-- Returns       : @ResponseJSON OUTPUT (NVARCHAR(MAX)) and a single-row
--                 result set, both shaped as:
--                 {
--                   "statusCode": <HTTP-style status code>,
--                   "status"    : "success" | "error",
--                   "message"   : "<human readable message>",
--                   "data"      : { "otp": "<plain OTP>",
--                                   "expiresAt": "<datetime>" } | null
--                 }
--
--                 HTTP-style status codes used:
--                   200 - OK                  : OTP generated/resent successfully
--                   400 - Bad Request         : Missing/invalid input, bad decrypt
--                   404 - Not Found           : No matching OTP record
--                   409 - Conflict            : OTP already used/verified
--                   429 - Too Many Requests   : Cooldown period not yet elapsed
--                   500 - Internal Server Err : Unhandled exception
--
-- Security Note : The response deliberately carries the OTP in plain text so
--                 the calling application layer can dispatch it (SMS/email/
--                 push). This procedure must only ever be called from a
--                 trusted server-side layer, never exposed directly to a
--                 public/client-facing endpoint.
-- -----------------------------------------------------------------------------
-- Change Log
-- -----------------------------------------------------------------------------
-- Date          Author            Description
-- -----------------------------------------------------------------------------
-- 22-Sep-2026   Venkata Ramana    Initial version.
-- 22-Sep-2026   Venkata Ramana    Pointed at real table Niv_Otp_Verifications.
--                                 OTP is now generated inside the procedure
--                                 via dbo.UFN_GenerateOtp(6) instead of being
--                                 passed in encrypted. When the resend limit
--                                 is reached, a fresh OTP record is created
--                                 instead of returning an error. Expiry
--                                 changed to 15 minutes. otpId/resendCount
--                                 removed from the JSON response; plain OTP
--                                 added.
-- =============================================================================
CREATE   PROCEDURE [dbo].[usp_ResendOTP]
(
    @UID_Enc                 VARCHAR(200),
    @OTPType                 VARCHAR(50)    = 'UR',
    @identifier              varchar(50),
    @MaxResendLimit          INT            = 5,
    @ResendCooldownSeconds   INT            = 30,
    @OTPValidityMinutes      INT            = 15,
    @ResponseJSON            NVARCHAR(MAX)  OUTPUT
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    -- ---------------------------------------------------------------------
    -- Local variable declarations
    -- ---------------------------------------------------------------------
    DECLARE @PassPhrase      VARCHAR(50)  = 'KTS';
    DECLARE @DecryptedUID    BIGINT;
    DECLARE @PlainOtp        VARCHAR(10);
    DECLARE @OtpKeyBin          VARBINARY(MAX) = NULL;
    DECLARE @OtpId           BIGINT;
    DECLARE @ResendCount     INT;
    DECLARE @IsUsed          BIGINT;
    DECLARE @LastCreatedOn   DATETIME;
    DECLARE @NewExpiresAt    DATETIME;
    DECLARE @StatusCode      INT;
    DECLARE @StatusText      VARCHAR(20);
    DECLARE @Message         VARCHAR(200);
    -- Default/fallback response; overwritten as execution proceeds
    SET @StatusCode = 500;
    SET @StatusText = 'error';
    SET @Message    = 'Unexpected error.';
    BEGIN TRY
        -- -------------------------------------------------------------
        -- 1. Basic input validation                         (400)
        -- -------------------------------------------------------------
        IF @UID_Enc IS NULL
        BEGIN
            SET @StatusCode = 400;
            SET @StatusText = 'error';
            SET @Message    = 'UID is required.';
            GOTO BuildResponse;
        END
        -- -------------------------------------------------------------
        -- 2. Decrypt inbound UID
        --    TRY_CONVERT so a malformed/garbage decrypt fails
        --    gracefully as a 400 instead of an unhandled error.
        -- -------------------------------------------------------------
        SET @OtpKeyBin = CAST(N'' AS XML).value('xs:base64Binary(sql:variable("@UID_Enc"))', 'VARBINARY(MAX)');
        SET @DecryptedUID = TRY_CONVERT(BIGINT, CONVERT(VARCHAR(20), DecryptByPassPhrase(@PassPhrase, @OtpKeyBin)));
                             
        IF @DecryptedUID IS NULL
        BEGIN
            SET @StatusCode = 400;
            SET @StatusText = 'error';
            SET @Message    = 'Invalid UID.';
            GOTO BuildResponse;
        END
        -- -------------------------------------------------------------
        -- 3. Locate the latest OTP record for this user/type  (404)
        --    NOTE: filtering on otp_type. If you meant the identifier
        --    column (email/mobile) instead, change otp_type here.
        -- -------------------------------------------------------------
        SELECT TOP (1)
               @OtpId         = otp_id,
               @ResendCount   = resend_count,
               @IsUsed        = is_used,
               @LastCreatedOn = created_on
        FROM   dbo.Niv_Otp_Verifications
        WHERE  user_id  = @DecryptedUID
          AND  otp_type = @OTPType
          and identifier = @identifier
        ORDER BY created_on DESC;
        IF @OtpId IS NULL
        BEGIN
            SET @StatusCode = 404;
            SET @StatusText = 'error';
            SET @Message    = 'No OTP record found for this user/type.';
            GOTO BuildResponse;
        END
        -- -------------------------------------------------------------
        -- 4. Business rule validations                  (409 / 429)
        -- -------------------------------------------------------------
        IF @IsUsed = 1
        BEGIN
            SET @StatusCode = 409;
            SET @StatusText = 'error';
            SET @Message    = 'OTP already used/verified. Please request a new OTP.';
            GOTO BuildResponse;
        END
        IF @LastCreatedOn IS NOT NULL
           AND DATEDIFF(SECOND, @LastCreatedOn, GETDATE()) < @ResendCooldownSeconds
        BEGIN
            SET @StatusCode = 429;
            SET @StatusText = 'error';
            SET @Message    = 'Please wait before requesting another OTP.';
            GOTO BuildResponse;
        END
        -- -------------------------------------------------------------
        -- 5. Generate the new OTP and persist it
        -- -------------------------------------------------------------
        SET @PlainOtp     = dbo.UFN_GenerateOtp(6, NEWID());
        SET @NewExpiresAt = DATEADD(MINUTE, @OTPValidityMinutes, GETDATE());
        BEGIN TRANSACTION;
            IF @ResendCount >= @MaxResendLimit
            BEGIN
                -- Resend limit hit on the existing record: start a fresh
                -- OTP record instead of erroring out.
                INSERT INTO dbo.Niv_Otp_Verifications
                       (user_id, identifier, otp_type, is_used, attempts,
                        expires_at, created_on, otp_hash, resend_count)
                SELECT @DecryptedUID,
                       identifier,          -- carry the original identifier value forward
                       otp_type,
                       0,
                       0,
                       @NewExpiresAt,
                       GETDATE(),
                       ENCRYPTBYPASSPHRASE(@PassPhrase, @PlainOtp),
                       0
                FROM   dbo.Niv_Otp_Verifications
                WHERE  otp_id = @OtpId;
                SET @Message = 'Resend limit reached; a new OTP has been generated.';
            END
            ELSE
            BEGIN
                -- Still within the resend allowance: update the existing record.
                UPDATE dbo.Niv_Otp_Verifications
                SET    otp_hash     = ENCRYPTBYPASSPHRASE(@PassPhrase, @PlainOtp),
                       expires_at   = @NewExpiresAt,
                       created_on   = GETDATE(),
                       is_used      = 0,
                       attempts     = 0,
                       resend_count = resend_count + 1
                WHERE  otp_id = @OtpId;
                SET @Message = 'OTP resent successfully.';
            END
        COMMIT TRANSACTION;
        SET @StatusCode = 200;
        SET @StatusText = 'success';
    END TRY
    BEGIN CATCH
        -- Roll back only when a transaction is actually open and
        -- salvageable (XACT_STATE() <> 0 covers both committable and
        -- doomed transactions).
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @StatusCode = 500;
        SET @StatusText = 'error';
        SET @Message    = ERROR_MESSAGE();
    END CATCH
    -- ---------------------------------------------------------------------
    -- 6. Build and return the JSON response
    -- ---------------------------------------------------------------------
    BuildResponse:
    SET @ResponseJSON = (
    SELECT
        @StatusCode AS statusCode,
        @StatusText AS status,
        @Message    AS message,
        @DecryptedUID as UID,
        JSON_QUERY(
            CASE WHEN @StatusCode = 200 THEN
                (
                    SELECT
                        @PlainOtp     AS otp,
                        @identifier   AS identifier,
                        @NewExpiresAt AS expiresAt
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                )
            ELSE NULL
            END
        ) AS [data]
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
);
    -- Result set form, for callers that prefer a query result over the
    -- OUTPUT parameter (e.g. app layers that read the first result set).
    --SELECT @ResponseJSON AS ResponseJson;
END
GO
