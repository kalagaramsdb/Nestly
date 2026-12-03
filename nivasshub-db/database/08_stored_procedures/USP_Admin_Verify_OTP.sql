/****** Object:  StoredProcedure [dbo].[USP_Admin_Verify_OTP]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- ============================================================================
-- Procedure   : USP_Verify_OTP
-- Author      : Himasaiteja Tummala
-- Verified By : Venkata Ramana
-- Created     : 2026-08-13
-- Modified BY : Venkata Ramana
-- Modified    : 2026-08-13 - Bug fixes, redundancy removal, try/catch,
--               transaction handling, corrected HTTP status codes,
--               fixed early-return validation, corrected misspelled
--               procedure name and messages, added detailed comments,
--               fixed VARBINARY->BIGINT conversion bug (see change log)
-- Modified    : 2026-08-14 - Modified By: Venkata Ramana
--               SECURITY FIX (change log item 11 below): on successful
--               verification, FP_Token is no longer just a re-encrypted
--               UserId - it is now a random, single-use, short-lived
--               token backed by dbo.Niv_Password_Reset_Sessions. See
--               00_Schema_Prereq_Password_Reset_Sessions.sql, which
--               must be run once before this revision is deployed.
--
-- Purpose     : Verifies a one-time password (OTP) supplied by an admin
--               user against a previously issued, unexpired, unused OTP
--               record, after confirming that the requesting admin
--               account (and its role/society) is currently active.
--               On success, mints a single-use password-reset session
--               token for USP_Reset_Password to consume.
--
-- Parameters  : @otp        - The OTP value entered by the user
--               @FP_Token   - Base64-encoded, encrypted token that
--                             resolves to the internal UserId (issued
--                             by USP_Forget_Password_Umail_Check)
--               @identifier - The channel the OTP was sent to
--                             (e.g. e-mail address or mobile number)
--               @OTP_Type   - The type/category of OTP being verified
--                             (e.g. 'FP' for Forgot Password)
--
-- Returns     : A single JSON object:
--                   { "Status": <http-style code>, "OTP": <otp or null>,
--                     "FP_Token": <reset session token (GUID) or null>,
--                     "Message": <human readable message> }
--
--               HTTP-style status codes used:
--                   200 - OTP verified successfully
--                   400 - Bad request (missing parameter, malformed/
--                         invalid token, wrong OTP, expired OTP)
--                   403 - Forbidden (user not an admin / inactive role /
--                         inactive society)
--                   404 - Not Found (no pending OTP request matches the
--                         supplied user/identifier/type)
--                   500 - Unexpected server error (see Message)
--
-- Change Log  :
--   1-10. (unchanged from prior revision - see history)
--   11. SECURITY FIX: the old @FP_Token returned on success was
--       EncryptByPassPhrase(UserId) - IDENTICAL in shape to the token
--       USP_Forget_Password_Umail_Check already hands out BEFORE any
--       OTP is sent. Nothing in the token itself proved OTP had been
--       verified, so a caller who could produce/replay a valid-looking
--       encrypted-UserId token could reach password reset without ever
--       verifying an OTP. Fixed by minting a random UNIQUEIDENTIFIER,
--       storing it in dbo.Niv_Password_Reset_Sessions with a short
--       expiry and is_used flag, and returning THAT as FP_Token. Any
--       previously-issued, still-unused reset session for this user is
--       invalidated first (same "at most one valid at a time" pattern
--       used for OTP rows in USP_Forget_Password_Umail_Check), so an
--       older leaked/unused session token can't be replayed alongside
--       a newer one.
-- ============================================================================
CREATE   PROCEDURE [dbo].[USP_Admin_Verify_OTP]
    @otp        VARCHAR(20),
    @FP_Token   VARCHAR(50),
    @identifier VARCHAR(10),
    @OTP_Type   VARCHAR(10)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    -- ------------------------------------------------------------------
    -- Sanitize inputs
    -- ------------------------------------------------------------------
    SET @otp        = LTRIM(RTRIM(ISNULL(@otp, '')));
    SET @FP_Token   = LTRIM(RTRIM(ISNULL(@FP_Token, '')));
    SET @identifier = LTRIM(RTRIM(ISNULL(@identifier, '')));
    SET @OTP_Type   = LTRIM(RTRIM(ISNULL(@OTP_Type, '')));
    DECLARE @ErrorMsg          VARCHAR(500)   = NULL;
    DECLARE @HttpStatusCode    INT            = NULL;
    DECLARE @PassPhrase        VARCHAR(100)   = 'KTS';
    DECLARE @UserId            BIGINT         = NULL;
    DECLARE @RoleId            BIGINT         = NULL;
    DECLARE @SocietyId         BIGINT         = NULL;
    DECLARE @AdminUserId       BIGINT         = NULL;
    DECLARE @FP_Token_Binary   VARBINARY(MAX) = NULL;
    DECLARE @OtpVerificationId BIGINT         = NULL;
    DECLARE @StoredOtp         VARCHAR(20)    = NULL;
    DECLARE @OtpExpiresAt      DATETIME       = NULL;
    -- ---- Reset-session token (Option A) ----
    DECLARE @ResetToken                    UNIQUEIDENTIFIER = NULL;
    DECLARE @ResetSessionValidityMinutes   INT              = 10;  -- tune as needed
    -- ------------------------------------------------------------------
    -- Step 1: Required-field validation
    -- ------------------------------------------------------------------
    IF @otp = ''
    BEGIN
        SELECT 400 AS Status, NULL AS OTP, NULL AS FP_Token,
               'OTP is required.' AS Message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
        RETURN;
    END
    IF @FP_Token = ''
    BEGIN
        SELECT 400 AS Status, NULL AS OTP, NULL AS FP_Token,
               'Request declined. A valid user token is required.' AS Message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
        RETURN;
    END
    IF @identifier = ''
    BEGIN
        SELECT 400 AS Status, NULL AS OTP, NULL AS FP_Token,
               'Request declined. Identifier is required.' AS Message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
        RETURN;
    END
    IF @OTP_Type = ''
    BEGIN
        SELECT 400 AS Status, NULL AS OTP, NULL AS FP_Token,
               'Request declined. OTP type is required.' AS Message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
        RETURN;
    END
    BEGIN TRY
        -- --------------------------------------------------------------
        -- Step 2: Decrypt FP_Token (from USP_Forget_Password_Umail_Check)
        -- to resolve the internal UserId. Any malformed base64/
        -- ciphertext is treated as an invalid token (400), not a
        -- server error.
        -- --------------------------------------------------------------
        BEGIN TRY
            DECLARE @FP_Token_Base64 VARCHAR(200)
            SET @FP_Token_Base64 = @FP_Token
            SET @FP_Token_Binary =
                CAST('' AS XML).value('xs:base64Binary(sql:variable("@FP_Token_Base64"))', 'VARBINARY(MAX)');
            SET @UserId = TRY_CONVERT(
                BIGINT,
                CONVERT(VARCHAR(20), DecryptByPassPhrase(@PassPhrase, @FP_Token_Binary))
            );
        END TRY
        BEGIN CATCH
            SET @UserId = NULL;
        END CATCH
        IF @UserId IS NULL OR @UserId <= 0
        BEGIN
            SELECT 400 AS Status, NULL AS OTP, NULL AS FP_Token,
                   'Invalid or expired token. Please restart the process.' AS Message
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
            RETURN;
        END
        -- --------------------------------------------------------------
        -- Step 3: Confirm the resolved user is an active administrator
        -- with an active role and an active society.
        -- --------------------------------------------------------------
        SELECT
            @AdminUserId = admin_user_id,
            @RoleId      = role_id,
            @SocietyId   = society_id
        FROM Niv_Admin_Users WITH (NOLOCK)
        WHERE user_id = @UserId
          AND is_active = 'A';
        IF @AdminUserId IS NULL OR @AdminUserId = 0
        BEGIN
            SELECT 403 AS Status, NULL AS OTP, NULL AS FP_Token,
                   'User is not an active administrator.' AS Message
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
            RETURN;
        END
        IF NOT EXISTS (SELECT 1 FROM Niv_Roles WITH (NOLOCK) WHERE role_id = @RoleId AND isactive = 'A')
        BEGIN
            SELECT 403 AS Status, NULL AS OTP, NULL AS FP_Token,
                   'User role is not active.' AS Message
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
            RETURN;
        END
        IF NOT EXISTS (SELECT 1 FROM Niv_Society_Registrations WITH (NOLOCK) WHERE soc_id = @SocietyId AND isactive = 'A')
        BEGIN
            SELECT 403 AS Status, NULL AS OTP, NULL AS FP_Token,
                   'Society associated with this user is not active.' AS Message
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
            RETURN;
        END
        -- --------------------------------------------------------------
        -- Step 4: Locate the most recent pending OTP for this
        -- user/identifier/type and lock it for the duration of the
        -- transaction so concurrent verify attempts can't race.
        -- --------------------------------------------------------------
        BEGIN TRAN;
        SELECT TOP (1)
            @OtpVerificationId = otp_id,
            @StoredOtp         = CONVERT(VARCHAR(20), DecryptByPassPhrase(@PassPhrase, otp_hash)),
            @OtpExpiresAt      = expires_at
        FROM Niv_Otp_Verifications WITH (ROWLOCK, UPDLOCK)
        WHERE user_id    = @UserId
          AND identifier = @identifier
          AND otp_type   = @OTP_Type
          AND is_used    = 0
        ORDER BY otp_id DESC;
        IF @OtpVerificationId IS NULL
        BEGIN
            SET @HttpStatusCode = 404;
            SET @ErrorMsg       = 'No pending OTP request found. Please request a new OTP.';
        END
        ELSE IF @OtpExpiresAt < GETDATE()
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorMsg       = 'This OTP has expired. Please request a new OTP.';
        END
        ELSE IF @StoredOtp <> @otp
        BEGIN
            UPDATE Niv_Otp_Verifications WITH (ROWLOCK)
            SET attempts = attempts + 1
            WHERE otp_id = @OtpVerificationId;
            SET @HttpStatusCode = 400;
            SET @ErrorMsg       = 'Invalid OTP. Please try again.';
        END
        ELSE
        BEGIN
            UPDATE Niv_Otp_Verifications WITH (ROWLOCK)
            SET is_used = 1
            WHERE otp_id = @OtpVerificationId;
            -- SECURITY FIX (#11): invalidate any previously-issued,
            -- still-unused password-reset session for this user before
            -- minting a new one, so at most one reset session is ever
            -- valid at a time (mirrors the OTP-invalidation pattern in
            -- USP_Forget_Password_Umail_Check).
            UPDATE Niv_Password_Reset_Sessions WITH (ROWLOCK)
            SET is_used = 1
            WHERE user_id    = @UserId
              AND is_used    = 0
              AND expires_at > GETDATE();
            SET @ResetToken = NEWID();
            INSERT INTO Niv_Password_Reset_Sessions
                (reset_token, user_id, is_used, expires_at)
            VALUES
                (@ResetToken, @UserId, 0, DATEADD(MINUTE, @ResetSessionValidityMinutes, GETDATE()));
            SET @HttpStatusCode = 200;
            SET @ErrorMsg       = 'OTP verified successfully.';
        END
        COMMIT TRAN;
        -- --------------------------------------------------------------
        -- Step 5: Return result. On success, FP_Token is the new
        -- single-use password-reset session token (NOT a re-encrypted
        -- UserId) - this is what USP_Reset_Password must be called with.
        -- --------------------------------------------------------------
        SELECT
            @HttpStatusCode AS Status,
            CASE WHEN @HttpStatusCode = 200 THEN @otp ELSE NULL END AS OTP,
            CASE WHEN @HttpStatusCode = 200
                 THEN CONVERT(VARCHAR(50), @ResetToken)
                 ELSE NULL END AS FP_Token,
            @ErrorMsg AS Message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRAN;
        SELECT
            500 AS Status,
            NULL AS OTP,
            NULL AS FP_Token,
            CONCAT('Unexpected server error: ', ERROR_MESSAGE()) AS Message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
    END CATCH
END
GO
