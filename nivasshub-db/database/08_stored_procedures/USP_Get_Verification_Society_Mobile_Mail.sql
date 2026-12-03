/****** Object:  StoredProcedure [dbo].[USP_Get_Verification_Society_Mobile_Mail]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE PROCEDURE [dbo].[USP_Get_Verification_Society_Mobile_Mail]
    @session_token VARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @ErrorMsg      VARCHAR(500) = NULL;
    DECLARE @ErrorCode     INT          = NULL;
    DECLARE @PassPhrase    VARCHAR(100) = 'KTS';
    DECLARE @soc_id        BIGINT;
    DECLARE @expires_at    DATETIME;
    DECLARE @stat          VARCHAR(10);   -- Token status ('A' = Active/unused/valid)
    DECLARE @ProfileJson   NVARCHAR(MAX) = NULL;
    -- 1. Input validation
    SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
    IF @session_token = ''
    BEGIN
        SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Session token is required.';
    END
    -- 2. Resolve token
    IF @ErrorMsg IS NULL
    BEGIN
        SELECT TOP (1)
            @soc_id     = society_id,
            @expires_at = expires_at,
            @stat       = status
        FROM Niv_Society_Tokens WITH (NOLOCK)
        WHERE CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, token)) = @session_token
        ORDER BY expires_at DESC;
        IF @soc_id IS NULL
        BEGIN
            SET @ErrorCode = 401;
            SET @ErrorMsg  = 'Invalid session token.';
        END
    END
    -- 3. Token status check ('A' = Active/valid; anything else = already used)
    IF @ErrorMsg IS NULL AND @stat <> 'A'
    BEGIN
        SET @ErrorCode = 409;
        SET @ErrorMsg  = 'Token is already used.';
    END
    -- 4. Token expiry check
    IF @ErrorMsg IS NULL AND @expires_at < GETDATE()
    BEGIN
        SET @ErrorCode = 410;
        SET @ErrorMsg  = 'Session expired.';
    END
    -- 5. Society existence check
    IF @ErrorMsg IS NULL
       AND NOT EXISTS (SELECT 1 FROM Niv_Society_Registrations WITH (NOLOCK) WHERE soc_id = @soc_id)
    BEGIN
        SET @ErrorCode = 404;
        SET @ErrorMsg  = 'Society not found.';
    END
    -- 6. Society registration state check (isactive = 'P' is a different column)
    IF @ErrorMsg IS NULL
       AND NOT EXISTS (SELECT 1 FROM Niv_Society_Registrations WITH (NOLOCK) WHERE soc_id = @soc_id AND isactive = 'P')
    BEGIN
        SET @ErrorCode = 422;
        SET @ErrorMsg  = 'Society registration is not in a pending state.';
    END
    -- 7. Fetch KYC data
    IF @ErrorMsg IS NULL
    BEGIN
        BEGIN TRY
            BEGIN TRAN;
                SELECT @ProfileJson = dbo.fn_GetSocietyRegistrationJson(@soc_id);
            COMMIT TRAN;
            SET @ErrorCode = 200;
            SET @ErrorMsg  = 'Details fetched successfully.';
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0
                ROLLBACK TRAN;
            SET @ProfileJson = NULL;
            SET @ErrorCode   = 500;
            SET @ErrorMsg    = 'An error occurred while fetching society details: ' + ERROR_MESSAGE();
        END CATCH
    END
    -- 8. Response
    SELECT
        @ErrorCode               AS StatusCode,
        @ErrorMsg                AS Message,
        JSON_QUERY(@ProfileJson) AS Data
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
END
GO
