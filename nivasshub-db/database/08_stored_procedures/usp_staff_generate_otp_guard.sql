/****** Object:  StoredProcedure [dbo].[usp_staff_generate_otp_guard]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE   PROCEDURE [dbo].[usp_staff_generate_otp_guard]
    @vendor_id   BIGINT,
    @identifier  VARCHAR(500),
    @otp_type    VARCHAR(50),
    @ttl_seconds INT = 300,
    @max_resends INT = 3,
    @otp         VARCHAR(10) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    BEGIN TRAN;
    -- Rate limit: OTPs issued in the last 10 minutes
    DECLARE @recent INT = (
        SELECT COUNT(*) FROM dbo.NIV_Staff_Otp_Verifications WITH (UPDLOCK, HOLDLOCK)
        WHERE vendor_id  = @vendor_id
          AND identifier = @identifier
          AND otp_type   = @otp_type
          AND created_on > DATEADD(MINUTE, -10, GETDATE())
    );
    IF @recent >= @max_resends
    BEGIN
        ROLLBACK;
        THROW 50001, 'Too many OTP requests. Try again later.', 1;
    END
    -- Invalidate previous active OTPs
    UPDATE dbo.NIV_Staff_Otp_Verifications
    SET is_used = 1
    WHERE vendor_id  = @vendor_id
      AND identifier = @identifier
      AND otp_type   = @otp_type
      AND is_used    = 0;
    -- Time-based OTP (your logic): always 6 digits
    DECLARE @dt DATETIME = GETDATE();
    SET @otp = CONCAT(
        LEFT(CAST(YEAR(@dt) AS VARCHAR(4)), 1),
        RIGHT('0' + CAST(DATEPART(SECOND, @dt) AS VARCHAR(2)), 2),
        RIGHT('00' + CAST(DATEPART(MILLISECOND, @dt) AS VARCHAR(3)), 3)
    );
    -- Secure alternative: replace the block above with this
    -- SET @otp = RIGHT('000000' + CAST(CAST(CRYPT_GEN_RANDOM(4) AS BIGINT) % 1000000 AS VARCHAR(7)), 6);
    -- Save encrypted OTP
        INSERT INTO dbo.NIV_Staff_Otp_Verifications
        (vendor_id, identifier, otp_type, otp_hash, resend_count, expires_at, created_on)
    VALUES (
        @vendor_id,
        @identifier,
        @otp_type,
        EncryptByPassPhrase('KTS', @otp),
        @recent,
        DATEADD(SECOND, @ttl_seconds, @dt),
        @dt
    );
    COMMIT;
END
GO
