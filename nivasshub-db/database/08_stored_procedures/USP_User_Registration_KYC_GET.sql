/****** Object:  StoredProcedure [dbo].[USP_User_Registration_KYC_GET]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================================================
-- Procedure:    dbo.USP_User_Registration_KYC_GET
-- Author:       Venkata Ramana
-- Create Date:  2026-09-22
-- Modified By:  Venkata Ramana
-- Modified Date: 2026-09-22
-- Description:  Returns the list of KYC (Know Your Customer) documents
--               applicable to the role of the user identified by the
--               encrypted @user_token, filtered by the user's country
--               (India vs. Rest of World). Also returns the documents the
--               user has already uploaded, with their verification status.
--
-- Parameters:
--   @user_token   VARCHAR(MAX)  Base64-encoded, passphrase-encrypted user id
--                                (encrypted using DecryptByPassPhrase).
--
-- Returns:
--   A single JSON object:
--   {
--     "statusCode": <int>,     -- HTTP-style status code (200/400/401/404/500)
--     "status":     <string>,  -- "success" | "error"
--     "message":    <string>,  -- Human-readable status message
--     "data":       [ ... ],   -- Array of applicable KYC document objects
--                              -- (empty if none)
--     "uploadedDocuments": [ ... ],  -- Array of documents uploaded by the
--                                    -- user (empty if none)
--     "uploadedDocumentsMessage": <string|null>
--                              -- "Documents are not uploaded" when the user
--                              -- has no uploaded documents, otherwise null
--   }
--
-- Change Log:
--   Date          Author              Description
--   -----------   ------------------  -----------------------------------------
--   2026-09-22        Venkata Ramana      Initial version.
--   2026-09-22    Venkata Ramana        - Fixed reference to an undeclared
--                                        @UID_Enc variable; token decryption now
--                                        correctly uses the @user_token parameter.
--                                      - Removed duplicate NULL-check block.
--                                      - Removed unused @PlainOtp variable
--                                        (leftover from an OTP procedure template).
--                                      - Added the missing BuildResponse label and
--                                        a final JSON response block (the original
--                                        procedure never returned any output and
--                                        would not even compile, since GOTO pointed
--                                        to a non-existent label).
--                                      - Added user-not-found and role-not-found
--                                        validation, mapped to HTTP 404.
--                                      - Wrapped logic in TRY/CATCH with an explicit
--                                        transaction and ROLLBACK on error.
--                                      - Standardized HTTP-style status codes:
--                                          200 OK, 400 Bad Request,
--                                          401 Unauthorized, 404 Not Found,
--                                          500 Internal Server Error.
--                                      - Normalized variable naming, casing and
--                                        4-space indentation throughout.
--                                      - Corrected spelling in status messages.
--                                      - Consolidated the India / non-India
--                                        branches into a single query.
--                                      - Response is now returned as JSON via
--                                        FOR JSON PATH.
--   2026-10-09     Venkata Ramana      - Added "uploadedDocuments" JSON array
--                                        (user's documents from
--                                        NIV_User_KYC_Documents) to the response.
--                                      - Returns "Documents are not uploaded" in
--                                        "uploadedDocumentsMessage" when the user
--                                        has no uploaded documents.
--                                      - Added missing 'R' (Rejected) mapping to
--                                        the Document_Status CASE expression.
-- =============================================================================
CREATE PROCEDURE [dbo].[USP_User_Registration_KYC_GET]
    @user_token VARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    ----------------------------------------------------------------------------
    -- Variable declarations
    ----------------------------------------------------------------------------
    DECLARE @PassPhrase       VARCHAR(50)  = 'KTS';   -- TODO: move to secure config / Key Vault
    DECLARE @TokenBin         VARBINARY(MAX);
    DECLARE @DecryptedUID     BIGINT;
    DECLARE @CountryCode      VARCHAR(100);
    DECLARE @CountryShortCode VARCHAR(100);
    DECLARE @SocietyId        BIGINT;
    DECLARE @RoleId           BIGINT;
    DECLARE @RoleType         VARCHAR(100);
    DECLARE @DocumentsJson    NVARCHAR(MAX);
    DECLARE @UploadedDocsJson NVARCHAR(MAX);
    DECLARE @UploadedDocsMsg  VARCHAR(100);
     
    DECLARE @StatusCode INT          = 500;
    DECLARE @StatusText VARCHAR(20)  = 'error';
    DECLARE @Message    VARCHAR(200) = 'Unexpected error.';
    ----------------------------------------------------------------------------
    -- 1. Basic input validation
    ----------------------------------------------------------------------------
    IF @user_token IS NULL OR LTRIM(RTRIM(@user_token)) = ''
    BEGIN
        SET @StatusCode = 400;   -- Bad Request
        SET @StatusText = 'error';
        SET @Message    = 'User token is required.';
        GOTO BuildResponse;
    END;
    BEGIN TRY
        BEGIN TRAN;
        ------------------------------------------------------------------------
        -- 2. Decrypt the incoming token to obtain the user id
        ------------------------------------------------------------------------
        SELECT @DecryptedUID = uid
        FROM   dbo.NIV_User_Registration_Token WITH (NOLOCK)
        WHERE  CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, session_token)) = @user_token;
        IF @DecryptedUID IS NULL
        BEGIN
            SET @StatusCode = 401;   -- Unauthorized: token could not be decrypted
            SET @StatusText = 'error';
            SET @Message    = 'Invalid or expired user token.';
            ROLLBACK TRAN;
            GOTO BuildResponse;
        END;
        ------------------------------------------------------------------------
        -- 3. Resolve user -> society -> country
        ------------------------------------------------------------------------
        SELECT
            @CountryCode = mobile_Country_Code,
            @SocietyId   = soc_id
        FROM dbo.Niv_Users WITH (NOLOCK)
        WHERE id = @DecryptedUID;
        IF @SocietyId IS NULL
        BEGIN
            SET @StatusCode = 404;   -- Not Found
            SET @StatusText = 'error';
            SET @Message    = 'User not found.';
            ROLLBACK TRAN;
            GOTO BuildResponse;
        END;
        SELECT @CountryShortCode = country_short_code
        FROM dbo.Niv_Country_List WITH (NOLOCK)
        WHERE country_calling_code = @CountryCode;
        ------------------------------------------------------------------------
        -- 4. Resolve the user's active role
        ------------------------------------------------------------------------
        SELECT @RoleId = role_id
        FROM dbo.Niv_User_Roles WITH (NOLOCK)
        WHERE user_id    = @DecryptedUID
          AND society_id = @SocietyId;
        SELECT @RoleType = name
        FROM dbo.Niv_Roles WITH (NOLOCK)
        WHERE role_id   = @RoleId AND role_type IN ('U')
          AND isactive  = 'A';
        IF @RoleType IS NULL
        BEGIN
            SET @StatusCode = 404;   -- Not Found
            SET @StatusText = 'error';
            SET @Message    = 'Active role not found for this user.';
            ROLLBACK TRAN;
            GOTO BuildResponse;
        END;
        
        ------------------------------------------------------------------------
        -- 5. Fetch applicable KYC documents (India vs. rest of world)
        ------------------------------------------------------------------------
        IF @CountryShortCode = 'IN'
        BEGIN
            SELECT @DocumentsJson = (
                SELECT
                    document_name_id,
                    document_name,
                    description,
                    CASE WHEN is_mandatory = 'Y' THEN 'Mandatory' ELSE 'Not Mandatory' END AS is_mandatory
                FROM dbo.Niv_KYC_Document_Master WITH (NOLOCK)
                WHERE is_active    = 'A'
                  AND user_type    = 'U'
                  AND KYC_for      = @RoleType
                  AND country_code = 'IN'
                FOR JSON PATH
            );
        END
        ELSE
        BEGIN
            -- Also covers the case where @CountryShortCode is NULL
            -- (country not found in Niv_Country_List), matching the
            -- original procedure's fall-through behavior.
            SELECT @DocumentsJson = (
                SELECT
                    document_name_id,
                    document_name,
                    description,
                    CASE WHEN is_mandatory = 'Y' THEN 'Mandatory' ELSE 'Not Mandatory' END AS is_mandatory
                FROM dbo.Niv_KYC_Document_Master WITH (NOLOCK)
                WHERE is_active    = 'A'
                  AND user_type    = 'U'
                  AND KYC_for      = @RoleType
                  AND country_code <> 'IN'
                FOR JSON PATH
            );
        END;
        ------------------------------------------------------------------------
        -- 5b. Fetch documents already uploaded by the user
        ------------------------------------------------------------------------
        SELECT @UploadedDocsJson = (
            SELECT
                document_name_id,
                (SELECT  u.name
                 FROM   dbo.Niv_Users u WITH (NOLOCK)
                 WHERE  u.id = d.user_id)                         AS User_Name,
                CASE d.user_type
                    WHEN 'U' THEN 'Owner'
                    WHEN 'T' THEN 'Tenant'
                END                                               AS User_Type,
                (SELECT k.document_name
                 FROM   dbo.Niv_KYC_Document_Master k WITH (NOLOCK)
                 WHERE  k.document_name_id = d.document_name_id)  AS document_name,
                CASE d.status
                    WHEN 'A' THEN 'Document Approved'
                    WHEN 'P' THEN 'Document is in pending state'
                    WHEN 'I' THEN 'Document Verification In-Progress'
                    WHEN 'R' THEN 'Document Rejected'
                END                                               AS Document_Status,
                d.document_url,
                CASE WHEN d.status = 'A'
                     THEN CONVERT(VARCHAR(20), d.approved_on, 120)
                     ELSE '-' END                                 AS Approved_on,
                d.uploaded_on,
                CASE WHEN d.status = 'R'
                     THEN CONVERT(VARCHAR(20), d.reviewed_on, 120)
                     ELSE '-' END                                 AS Rejected_On
            FROM dbo.NIV_User_KYC_Documents d WITH (NOLOCK)
            WHERE d.user_id = @DecryptedUID
            FOR JSON PATH
        );
        IF @UploadedDocsJson IS NULL
            SET @UploadedDocsMsg = 'Documents are not uploaded';
        ------------------------------------------------------------------------
        -- 6. Move the registration flow to the KYC step and extend the token
        ------------------------------------------------------------------------
        UPDATE dbo.NIV_User_Registration_Token WITH (ROWLOCK)
        SET    current_step  = 'UKYC',
               updated_on    = GETDATE(),
               expires_at    = DATEADD(DAY, 10, GETDATE())
        WHERE  uid = @DecryptedUID;
        SET @StatusCode = 200;   -- OK
        SET @StatusText = 'success';
        SET @Message    = 'KYC document list fetched successfully.';
        COMMIT TRAN;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0
            ROLLBACK TRAN;
        SET @StatusCode = 500;   -- Internal Server Error
        SET @StatusText = 'error';
        SET @Message    = ERROR_MESSAGE();
    END CATCH;
    ----------------------------------------------------------------------------
    -- 7. Build and return the JSON response
    ----------------------------------------------------------------------------
    BuildResponse:
    SELECT
        @StatusCode                                   AS statusCode,
        @StatusText                                   AS status,
        @Message                                      AS message,
        JSON_QUERY(ISNULL(@DocumentsJson, '[]'))      AS data,
        JSON_QUERY(ISNULL(@UploadedDocsJson, '[]'))   AS uploadedDocuments,
        @UploadedDocsMsg                              AS uploadedDocumentsMessage
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
END;
GO
