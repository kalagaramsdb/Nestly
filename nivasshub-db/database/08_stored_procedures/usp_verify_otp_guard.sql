/****** Object:  StoredProcedure [dbo].[usp_verify_otp_guard]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE   PROCEDURE [dbo].[usp_verify_otp_guard]
    @vendor_id    BIGINT,
    @identifier   VARCHAR(500),
    @otp_type     VARCHAR(50),
    @otp          VARCHAR(10),
    @max_attempts INT = 5,
    @is_valid     BIT          = 0 OUTPUT,
    @message      VARCHAR(200) = '' OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @is_valid = 0;
    SET @message  = 'Invalid OTP.';
    DECLARE @otp_id     BIGINT,
            @otp_hash   VARBINARY(128),
            @expires_at DATETIME,
            @attempts   INT,
            @stored_otp VARCHAR(10),
            @now        DATETIME = GETDATE(),
             @return_result  BIT          = 1  ;
    BEGIN TRAN;
    -- Latest active OTP (locked to prevent concurrent verification races)
    SELECT TOP (1)
           @otp_id     = v.otp_id,
           @otp_hash   = v.otp_hash,
           @expires_at = v.expires_at,
           @attempts   = v.attempts
    FROM dbo.NIV_Guard_Otp_Verifications v WITH (UPDLOCK, HOLDLOCK)
    WHERE v.vendor_id  = @vendor_id
      AND v.identifier = @identifier
      AND v.otp_type   = @otp_type
      AND v.is_used    = 0
    ORDER BY v.created_on DESC, v.otp_id DESC;
    IF @otp_id IS NULL
    BEGIN
        SET @message = 'No active OTP found. Please request a new one.';
    END
    ELSE IF @now > @expires_at
    BEGIN
        UPDATE dbo.NIV_Guard_Otp_Verifications SET is_used = 1 WHERE otp_id = @otp_id;
        SET @message = 'OTP has expired. Please request a new one.';
    END
    ELSE IF @attempts >= @max_attempts
    BEGIN
        UPDATE dbo.NIV_Guard_Otp_Verifications SET is_used = 1 WHERE otp_id = @otp_id;
        SET @message = 'Too many incorrect attempts. Please request a new OTP.';
    END
    ELSE
    BEGIN
        SET @stored_otp = convert(varchar(max),
            DecryptByPassPhrase('KTS', @otp_hash))
        IF @stored_otp IS NOT NULL AND @stored_otp = @otp
        BEGIN
            UPDATE dbo.NIV_Guard_Otp_Verifications
            SET is_used = 1
            WHERE otp_id = @otp_id;
            SET @is_valid = 1;
            SET @message  = 'OTP verified.';
        END
        ELSE
        BEGIN
            UPDATE dbo.NIV_Guard_Otp_Verifications
            SET attempts = attempts + 1
            WHERE otp_id = @otp_id;
            SET @message = CONCAT('Invalid OTP. Attempts left: ',
                                  @max_attempts - (@attempts + 1));
        END
    END
    COMMIT;
    IF @return_result = 1
        SELECT @is_valid AS is_valid, @message AS [message];
    -- Result set returned to the caller
    SELECT @is_valid AS is_valid, @message AS [message];
END
GO
