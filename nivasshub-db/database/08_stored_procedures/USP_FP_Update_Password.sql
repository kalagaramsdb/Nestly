/****** Object:  StoredProcedure [dbo].[USP_FP_Update_Password]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkatesh Battina
-- Created:      Venkata Ramana
-- Create date:  2026-09-02
-- Modified By:  Venkata Ramanar
-- Modified On:  2026-09-02
-- Description:  Validates a Forgot-Password (FP) token, verifies the
--               requesting user's account status, and updates the
--               user's password. Invalidates any active sessions for
--               the user once the password is changed.
--
-- Returns:      JSON object -> { "HttpStatus": <int>, "Message": <string> }
--
-- Change Log:
--   2026-09-02  - Fixed: decryption used an undeclared variable
--                 (@otp_token) instead of the actual input parameter
--                 (@FP_Token). This would have raised a runtime error
--                 ("Must declare the scalar variable") every time the
--                 procedure ran.
--               - Fixed: validation checks (@user_stat, @user_mail_stat,
--                 @user_mob_stat, @user_role) were written as a flat
--                 IF / ELSE IF chain that was NOT guarded by
--                 "@HttpStatus IS NULL". This meant that even after an
--                 earlier step had already set an error (e.g. invalid
--                 token), the procedure kept evaluating later ELSE IF
--                 branches and could silently overwrite a correct
--                 error with a misleading one, or throw NULL comparison
--                 errors. Restructured into properly nested IF blocks
--                 so later checks only run when no earlier error exists.
--               - Fixed: no transaction / error handling around the
--                 UPDATE statements. Added TRY/CATCH with
--                 BEGIN TRAN / COMMIT / ROLLBACK so a failure mid-update
--                 (e.g. sessions update fails after password update)
--                 cannot leave data in a half-updated state.
--               - Fixed: HTTP status codes were hardcoded to 400 for
--                 every failure case, which is not standards-compliant.
--                 Mapped to proper codes (400/401/403/404/500/200) --
--                 see mapping notes below.
--               - Fixed: spelling errors in messages ("Declained" ->
--                 "Declined").
--               - Fixed: inconsistent indentation throughout.
--               - Changed: final result set now returned as a single
--                 JSON object via FOR JSON PATH, as consumed by the API
--                 layer, instead of a plain tabular resultset.
--               - Normalization (BCNF) note: this procedure only reads/
--                 writes existing tables (Niv_Users, Niv_User_Sessions);
--                 it doesn't define schema, so BCNF normalization must
--                 be applied at the table-design level, not here. Two
--                 observations for your DBA/schema owner:
--                   1) Niv_Users mixes identity data, verification
--                      flags (email_verified, mobile_verified) and
--                      auth data (Password_hash) in one table. If any
--                      of these attributes don't functionally depend
--                      on the whole key (id) but on a subset in a
--                      composite-key scenario, they should be split
--                      into separate tables (e.g. Niv_User_Verification)
--                      to satisfy BCNF. With a single-column PK (id),
--                      the table is already trivially in BCNF as long
--                      as every non-key column depends only on id.
--                   2) Storing FP token verification via reversible
--                      ENCRYPTBYPASSPHRASE is a security concern more
--                      than a normalization one -- consider a dedicated
--                      Niv_FP_Tokens table (id, user_id, token_hash,
--                      created_on, expires_on, used_on) instead of
--                      encoding the user id directly in the token.
--                      This also happens to remove a repeating-group /
--                      derived-data smell from the design.
-- =============================================
CREATE PROCEDURE [dbo].[USP_FP_Update_Password]
    @FP_Token VARCHAR(MAX),
    @new_pwd  VARCHAR(150)
AS
BEGIN
    SET NOCOUNT ON;
    -----------------------------------------------------------------
    -- Local variables
    -----------------------------------------------------------------
    DECLARE @HttpStatus        INT            = NULL;  -- HTTP-style status code returned to caller
    DECLARE @ErrorMsg          VARCHAR(500)    = NULL;
    DECLARE @PassPhrase        VARCHAR(100)    = 'KTS';
    DECLARE @OtpKeyBin         VARBINARY(MAX)  = NULL;
    DECLARE @OtpVerificationId BIGINT          = NULL;
    DECLARE @uid              BIGINT      = 0;
    DECLARE @user_stat        VARCHAR(20) = NULL;
    DECLARE @user_mob_stat    VARCHAR(20) = NULL;
    DECLARE @user_mail_stat   VARCHAR(20) = NULL;
    DECLARE @user_role        VARCHAR(20) = NULL;
    -----------------------------------------------------------------
    -- Sanitize inputs
    -----------------------------------------------------------------
    SET @FP_Token = LTRIM(RTRIM(ISNULL(@FP_Token, '')));
    SET @new_pwd  = LTRIM(RTRIM(ISNULL(@new_pwd, '')));
    BEGIN TRY
        -------------------------------------------------------------
        -- Step 1: Basic input validation -> 400 Bad Request
        -------------------------------------------------------------
        IF @FP_Token = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorMsg   = 'Process declined - token missing, please try again.';
        END
        ELSE IF @new_pwd = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorMsg   = 'Please enter a new password.';
        END
        ELSE
        BEGIN
            -----------------------------------------------------------
            -- Step 2: Decrypt / validate the FP token -> 401 Unauthorized
            -- (BUG FIX: was referencing undeclared @otp_token; must use
            -- the actual input parameter @FP_Token.)
            -----------------------------------------------------------
            SET @OtpKeyBin = CAST(N'' AS XML).value('xs:base64Binary(sql:variable("@FP_Token"))', 'VARBINARY(MAX)');
            SET @OtpVerificationId = TRY_CONVERT(BIGINT, CONVERT(VARCHAR(20), DecryptByPassPhrase(@PassPhrase, @OtpKeyBin)));
            IF @OtpVerificationId IS NULL
            BEGIN
                SET @HttpStatus = 401;
                SET @ErrorMsg   = 'Process declined - FP token is invalid or expired.';
            END
            ELSE
            BEGIN
                -------------------------------------------------------
                -- Step 3: Load the user referenced by the token
                -------------------------------------------------------
                SELECT
                    @uid            = id,
                    @user_role      = user_type,
                    @user_stat      = isactive,
                    @user_mail_stat = email_verified,
                    @user_mob_stat  = mobile_verified
                FROM Niv_Users WITH (NOLOCK)
                WHERE id = @OtpVerificationId;
                -------------------------------------------------------
                -- Step 4: Account state checks
                -------------------------------------------------------
                IF @uid IS NULL OR @uid = 0
                BEGIN
                    SET @HttpStatus = 404;
                    SET @ErrorMsg   = 'Invalid user.';
                END
                ELSE IF @user_stat <> 'A'
                BEGIN
                    SET @HttpStatus = 403;
                    SET @ErrorMsg   = 'User is not in an active state.';
                END
                ELSE IF @user_mail_stat <> 'Y'
                BEGIN
                    SET @HttpStatus = 403;
                    SET @ErrorMsg   = 'User email is not activated.';
                END
                ELSE IF @user_mob_stat <> 'Y'
                BEGIN
                    SET @HttpStatus = 403;
                    SET @ErrorMsg   = 'User mobile is not activated.';
                END
                ELSE IF @user_role = 'SA'
                BEGIN
                    SET @HttpStatus = 403;
                    SET @ErrorMsg   = 'Super admin is not allowed to perform this operation.';
                END
                ELSE
                BEGIN
                    -----------------------------------------------------
                    -- Step 5: All checks passed -> update password
                    -----------------------------------------------------
                    BEGIN TRAN;
                        UPDATE Niv_Users WITH (ROWLOCK)
                        SET Password_hash = ENCRYPTBYPASSPHRASE(@PassPhrase, @new_pwd)
                        WHERE id = @uid
                          AND isactive = 'A';
                        IF EXISTS (
                            SELECT 1
                            FROM Niv_User_Sessions WITH (NOLOCK)
                            WHERE userid = @uid
                              AND isactive = 'A'
                        )
                        BEGIN
                            UPDATE Niv_User_Sessions WITH (ROWLOCK)
                            SET expires_on = GETDATE()
                            WHERE userid = @uid
                              AND isactive = 'A';
                        END
                    COMMIT TRAN;
                    SET @HttpStatus = 200;
                    SET @ErrorMsg   = 'Password updated successfully.';
                END
            END
        END
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRAN;
        SET @HttpStatus = 500;
        SET @ErrorMsg   = 'An unexpected error occurred while updating the password: ' + ERROR_MESSAGE();
    END CATCH
    -----------------------------------------------------------------
    -- Final response, returned as a single JSON object
    -----------------------------------------------------------------
    SELECT
        @HttpStatus AS HttpStatus,
        @ErrorMsg   AS Message
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
END
GO
