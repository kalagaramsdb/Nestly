/****** Object:  StoredProcedure [dbo].[USP_Admin_Profile_Update]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
/* =================================================================
   Procedure:    USP_Admin_Profile_Update
   Author:       Himasaiteja Tummala
   Created:      Venkata Ramana
   Create Date:  2026-08-11
   Description:  Updates an admin's own profile (name, email, mobile
                 number, password, profile picture URL) after
                 validating an active admin session. Only the
                 parameters the caller actually supplies (non-NULL)
                 are updated; any left NULL keep their existing
                 stored value (partial update).
   Modified History:
     ... (see prior history - unchanged) ...
     2026-08-28  (this pass)
         - VERIFIED (not a bug): @pwd IS NOT NULL already gates both
           the step-7 validation block and the step-9
           Niv_Admin_Users password UPDATE, so a caller who omits
           @pwd cannot cause password_hash to be overwritten with
           NULL. Left this gating structure unchanged.
         - Added password complexity requirements to step 7:
           minimum length 10, at least one uppercase letter, at
           least one lowercase letter, at least one digit, and at
           least one special (non-alphanumeric) character. Case
           checks use COLLATE Latin1_General_BIN so the result does
           not depend on whether the database's default collation is
           case-sensitive.
   ================================================================= */
CREATE PROCEDURE [dbo].[USP_Admin_Profile_Update]
    @session_token VARCHAR(MAX),
    @name          VARCHAR(500) = NULL,
    @email         VARCHAR(500) = NULL,
    @pwd           VARCHAR(200) = NULL,
    @mobile        VARCHAR(20)  = NULL,
    @profile_pic   VARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
    DECLARE @ErrorMsg          VARCHAR(500)  = NULL;
    DECLARE @ErrorCode         INT           = NULL;
    DECLARE @PassPhrase        VARCHAR(100)  = 'KTS';
    DECLARE @CurrentDateTime   DATETIME      = GETDATE();
    DECLARE @admin_id    BIGINT       = 0;
    DECLARE @internal_id BIGINT       = NULL;
    DECLARE @RoleName    VARCHAR(50)  = NULL;
    DECLARE @uid         VARCHAR(500) = '';
    DECLARE @mobCount    BIGINT       = 0;
    DECLARE @emailCount  BIGINT       = 0;
    -- 1) Session token must be supplied.
    IF @session_token = ''
    BEGIN
        SET @ErrorCode = 401;
        SET @ErrorMsg  = 'Invalid session token.';
    END
    -- 2) Resolve session via shared resolver.
    IF @ErrorCode IS NULL
    BEGIN
        SELECT TOP (1)
               @admin_id    = v.AdminUserId,
               @internal_id = v.UserId,
               @RoleName    = v.RoleName,
               @ErrorCode   = v.ErrorCode,
               @ErrorMsg    = v.ErrorMsg
        FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDateTime) AS v;
        IF @ErrorCode = 200
            SET @ErrorCode = NULL;
    END
    -- 3) Resolve internal id -> Niv_Users.user_id.
    IF @ErrorCode IS NULL
    BEGIN
        SELECT @uid = user_id
        FROM   Niv_Users WITH (NOLOCK)
        WHERE  id = @internal_id
               AND isactive = 'A';
        IF @uid IS NULL OR @uid = ''
        BEGIN
            SET @ErrorCode = 404;
            SET @ErrorMsg  = 'User account not found or inactive.';
        END
    END
    -- 4) Name (optional).
    IF @ErrorCode IS NULL AND @name IS NOT NULL
    BEGIN
        SET @name = LTRIM(RTRIM(@name));
        IF @name = ''
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'Name is required.';
        END
    END
    -- 5) Email (optional).
    IF @ErrorCode IS NULL AND @email IS NOT NULL
    BEGIN
        SET @email = LTRIM(RTRIM(@email));
        IF @email = '' OR @email NOT LIKE '%_@__%.__%'
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'A valid email address is required.';
        END
        ELSE
        BEGIN
            SELECT @emailCount = COUNT(*)
            FROM   Niv_Users WITH (NOLOCK)
            WHERE  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, email)) = @email
                   AND isactive = 'A'
                   AND user_id <> @uid;
            IF @emailCount > 0
            BEGIN
                SET @ErrorCode = 409;
                SET @ErrorMsg  = 'Email address is already in use.';
            END
        END
    END
    -- 6) Mobile number (optional).
    IF @ErrorCode IS NULL AND @mobile IS NOT NULL
    BEGIN
        SET @mobile = LTRIM(RTRIM(@mobile));
        IF @mobile = ''
           OR @mobile LIKE '%[^0-9]%'
           OR LEN(@mobile) <> 10
           OR LEFT(@mobile, 1) NOT IN ('6', '7', '8', '9')
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'A valid 10-digit mobile number is required.';
        END
        ELSE
        BEGIN
            SELECT @mobCount = COUNT(*)
            FROM   Niv_Users WITH (NOLOCK)
            WHERE  CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, mobile_number)) = @mobile
                   AND isactive = 'A'
                   AND user_id <> @uid;
            IF @mobCount > 0
            BEGIN
                SET @ErrorCode = 409;
                SET @ErrorMsg  = 'Mobile number is already in use.';
            END
        END
    END
    -- -----------------------------------------------------------------
    -- 7) Password (optional).
    --    Guarded by "@pwd IS NOT NULL" - if the caller does not supply
    --    a password, this entire block is skipped and password_hash
    --    is left untouched (verified: no NULL can be written here).
    --
    --    Complexity rules (added 2026-08-28):
    --      - length >= 10
    --      - at least one uppercase letter
    --      - at least one lowercase letter
    --      - at least one digit
    --      - at least one special (non-alphanumeric) character
    --    Case checks use COLLATE Latin1_General_BIN so the outcome
    --    does not depend on the database's default collation being
    --    case-sensitive or not.
    --
    --    NOTE: password is still stored with ENCRYPTBYPASSPHRASE, i.e.
    --    reversible encryption rather than a one-way hash - flagged
    --    previously as a separate concern, not changed here.
    -- -----------------------------------------------------------------
    IF @ErrorCode IS NULL AND @pwd IS NOT NULL
    BEGIN
        SET @pwd = LTRIM(RTRIM(@pwd));
        IF @pwd = ''
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'Password cannot be empty.';
        END
        ELSE IF LEN(@pwd) < 10
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'Password must be at least 10 characters long.';
        END
        ELSE IF @pwd NOT LIKE '%[A-Z]%' COLLATE Latin1_General_BIN
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'Password must contain at least one uppercase letter.';
        END
        ELSE IF @pwd NOT LIKE '%[a-z]%' COLLATE Latin1_General_BIN
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'Password must contain at least one lowercase letter.';
        END
        ELSE IF @pwd NOT LIKE '%[0-9]%'
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'Password must contain at least one number.';
        END
        ELSE IF PATINDEX('%[^a-zA-Z0-9]%', @pwd) = 0
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'Password must contain at least one special character.';
        END
    END
    -- 8) Profile picture URL (optional).
    IF @ErrorCode IS NULL AND @profile_pic IS NOT NULL
    BEGIN
        SET @profile_pic = LTRIM(RTRIM(@profile_pic));
        IF @profile_pic = ''
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'Profile picture URL is required.';
        END
    END
    -- 9) Only touch the database if every supplied field is valid.
    IF @ErrorCode IS NULL
    BEGIN
        SET XACT_ABORT ON;
        BEGIN TRY
            BEGIN TRANSACTION;
            IF @pwd IS NOT NULL
            BEGIN
                UPDATE Niv_Admin_Users WITH (ROWLOCK)
                SET    password_hash = ENCRYPTBYPASSPHRASE(@PassPhrase, @pwd)
                WHERE  admin_user_id = @admin_id
                       AND is_active = 'A';
                IF @@ROWCOUNT = 0
                BEGIN
                    ROLLBACK TRANSACTION;
                    SET @ErrorCode = 404;
                    SET @ErrorMsg  = 'Admin account not found for update.';
                END
            END
            IF @ErrorCode IS NULL
            BEGIN
                UPDATE Niv_Users WITH (ROWLOCK)
                SET    name            = COALESCE(@name, name),
                       email           = CASE WHEN @email IS NOT NULL
                                               THEN ENCRYPTBYPASSPHRASE(@PassPhrase, @email)
                                               ELSE email END,
                       mobile_number   = CASE WHEN @mobile IS NOT NULL
                                               THEN ENCRYPTBYPASSPHRASE(@PassPhrase, @mobile)
                                               ELSE mobile_number END,
                       profile_pic_url = COALESCE(@profile_pic, profile_pic_url)
                WHERE  user_id = @uid
                       AND isactive = 'A';
                IF @@ROWCOUNT = 0
                BEGIN
                    ROLLBACK TRANSACTION;
                    SET @ErrorCode = 404;
                    SET @ErrorMsg  = 'User profile not found for update.';
                END
                ELSE
                BEGIN
                    COMMIT TRANSACTION;
                    SET @ErrorCode = 200;
                    SET @ErrorMsg  = 'Profile updated successfully.';
                END
            END
        END TRY
        BEGIN CATCH
            IF @@TRANCOUNT > 0
                ROLLBACK TRANSACTION;
            SET @ErrorCode = 500;
            SET @ErrorMsg  = 'An error occurred while updating the profile: ' + ERROR_MESSAGE();
        END CATCH
    END
    -- 10) Always return the real outcome.
    SELECT (
        SELECT
            @ErrorCode AS Status,
            @ErrorMsg  AS Message
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
    ) AS Result;
END
GO
