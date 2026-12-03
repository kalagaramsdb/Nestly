/****** Object:  UserDefinedFunction [dbo].[UFN_GenerateOtp]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- ============================================================================
-- Function   : dbo.UFN_GenerateOtp
-- Purpose    : Generates a random numeric OTP of a configurable length and
--              ensures it does not collide with an existing active
--              (unused, unexpired) OTP in dbo.Niv_Otp_Verifications.
-- Author     : Himasaiteja Tummala
-- Created    : Venkata Ramana
-- Created On : 2026-08-13
-- Modified By: Venkata Ramana
-- Modified On: 2026-09-24
--
-- Parameters : @OtpLength - Number of digits, 1 to 20 (default 6)
--              @CallSeed  - Per-call random value. ALWAYS pass NEWID() from
--                           the caller. Without it, the digits depend only
--                           on the clock and session id.
--
-- Returns    : VARCHAR(20) - the OTP, always exactly @OtpLength characters.
--              Leading zeros are valid and preserved (e.g. '038471').
--              The OTP MUST be kept as a string at every hop (variable,
--              column, JSON, API, SMS/email template). Casting it to a
--              number drops the leading zero and produces a 5-digit OTP.
--              Returns NULL when:
--                - @OtpLength is NULL or outside 1..20
--                - no unique OTP was found within @MaxTries attempts
--              Callers must check for NULL before using the value.
--
-- Change Log
-- ----------------------------------------------------------------------------
-- 2026-08-13  Venkata Ramana  Initial version.
-- 2026-09-24  Venkata Ramana  Fixes:
--   1) Collision check: EncryptByPassPhrase() is non-deterministic (random
--      IV), so comparing otp_hash to a freshly encrypted value never
--      matched and duplicate OTPs could be issued. Active rows are now
--      decrypted and compared as plain text.
--   2) Removed the ABS(INT) overflow. The first 4 hash bytes are converted
--      to BIGINT (binary to bigint is zero-padded on the left, so the
--      result is 0..4294967295) and no ABS() is needed.
--   3) Added @OtpLength validation (1..20); returns NULL instead of
--      silently truncating or returning an empty string.
--   4) Added a retry cap (@MaxTries) so the outer loop always terminates.
--   5) Replaced GETDATE() (~3 ms resolution) with SYSDATETIME() in the seed.
-- ============================================================================
CREATE FUNCTION [dbo].[UFN_GenerateOtp]
(
    @OtpLength INT              = 6,
    @CallSeed  UNIQUEIDENTIFIER = NULL
)
RETURNS VARCHAR(20)
AS
BEGIN
    ----------------------------------------------------------------------
    -- Local variable declarations
    ----------------------------------------------------------------------
    DECLARE @Otp      VARCHAR(20);      -- Final generated OTP string
    DECLARE @i        INT;              -- Digit position counter
    DECLARE @Seed     VARBINARY(64);    -- Raw bytes fed into the hash
    DECLARE @Hash     VARBINARY(32);    -- SHA2_256 output (32 bytes)
    DECLARE @Digit    INT;              -- One extracted digit (0-9)
    DECLARE @Salt     INT = 0;          -- Rolling salt so every seed is unique
    DECLARE @Tries    INT = 0;          -- Collision retry counter
    DECLARE @MaxTries INT = 50;         -- Retry cap for the outer loop
    ----------------------------------------------------------------------
    -- Guard: length must fit VARCHAR(20) and be at least 1
    ----------------------------------------------------------------------
    IF @OtpLength IS NULL OR @OtpLength < 1 OR @OtpLength > 20
        RETURN NULL;
    ----------------------------------------------------------------------
    -- Outer loop: generate candidates until one is not currently active
    -- (unused and unexpired). Capped at @MaxTries so it always ends.
    ----------------------------------------------------------------------
    WHILE @Tries < @MaxTries
    BEGIN
        SET @Tries += 1;
        SET @Otp    = '';
        SET @i      = 0;
        ------------------------------------------------------------------
        -- Inner loop: build the OTP one digit at a time.
        ------------------------------------------------------------------
        WHILE @i < @OtpLength
        BEGIN
            SET @Seed = CAST(SYSDATETIME() AS VARBINARY(16))
                      + CAST(@@SPID        AS VARBINARY(4))
                      + CAST(@i            AS VARBINARY(4))
                      + CAST(@Salt         AS VARBINARY(4))
                      + ISNULL(CAST(@CallSeed AS VARBINARY(16)), 0x00);
            SET @Hash = HASHBYTES('SHA2_256', @Seed);
            -- First 4 bytes as an unsigned value (0..4294967295), mod 10.
            -- BIGINT avoids the INT_MIN overflow that ABS(INT) could hit.
            SET @Digit = CONVERT(BIGINT, SUBSTRING(@Hash, 1, 4)) % 10;
            SET @Otp += CAST(@Digit AS VARCHAR(1));
            SET @Salt += 1;
            SET @i    += 1;
        END
        ------------------------------------------------------------------
        -- Collision check: compare against the decrypted plain value of
        -- every active OTP. (Re-encrypting @Otp and comparing ciphertext
        -- cannot work because EncryptByPassPhrase uses a random IV.)
        ------------------------------------------------------------------
        IF NOT EXISTS (
            SELECT 1
            FROM   dbo.Niv_Otp_Verifications
            WHERE  is_used    = 0
              AND  expires_at > GETDATE()
              AND  CONVERT(VARCHAR(20), DecryptByPassPhrase('KTS', otp_hash)) = @Otp
        )
            RETURN @Otp;
        -- Collision: bump the salt so the next attempt uses a different seed
        SET @Salt += 1000;
    END
    -- No unique OTP found within @MaxTries attempts
    RETURN NULL;
END
GO
