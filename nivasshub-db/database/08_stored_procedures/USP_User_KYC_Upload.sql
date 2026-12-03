/****** Object:  StoredProcedure [dbo].[USP_User_KYC_Upload]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:        Venkata Ramana
-- Created:       Venkatesh Battina
-- Create date:   2026-09-22
-- Modified:      Venkata Ramana
-- Modified date: 2026-10-13
-- Description:   Uploads (inserts) or re-uploads (updates/versions) a KYC
--                document for a user. The incoming @user_id is the plain
--                registration session token (data.registrationToken returned
--                by USP_User_Registration_Mobile_Mail_Check, e.g.
--                'NIV_UR_202_20261007120503432303'). It is matched against
--                the stored, passphrase-encrypted session_token in
--                dbo.NIV_User_Registration_Token to resolve the numeric user
--                id. The user, society and document master record are then
--                validated, followed by a check on whether the document is
--                already in a state (pending review / rejected) that should
--                block a new upload.
--
-- Parameters:
--   @user_id    VARCHAR(MAX)    - Plain registration session token (see above).
--                                 Resolved internally into @DecryptedUID
--                                 (BIGINT) before any validation or data access.
--   @doc_id     VARCHAR(10)     - Document type/name identifier (references
--                                 Niv_KYC_Document_Master.document_name_id).
--   @doc_url    VARBINARY(MAX)  - Uploaded document content (binary).
--   @ipadd      VARCHAR(MAX)    - Caller IP address, recorded against the
--                                 user's registration token.
--   @useragent  VARCHAR(MAX)    - Caller user agent, recorded against the
--                                 user's registration token.
--
-- Returns:       A single JSON object (via FOR JSON PATH) with the shape:
--                  {
--                    "success"    : bit,
--                    "statusCode" : int,    -- plain HTTP status code
--                    "message"    : string,
--                    "data"       : { "sessionToken", "documentName",
--                                      "version", "actionPerformed" } | null
--                  }
--
--                HTTP status codes used:
--                  201 Created               - General success (new upload or
--                                              re-upload), but not all mandatory
--                                              KYC documents have been submitted yet
--                  202 Accepted              - Success, and every mandatory KYC
--                                              document (Niv_KYC_Document_Master:
--                                              user_type = user's type,
--                                              kyc_for = 'T', country_code = user's
--                                              country ('IN' or 'ALL'),
--                                              is_mandatory = 'Y') now has an
--                                              'A' or 'P' row for the user
--                                              (submission complete, awaiting
--                                              admin review)
--                  400 Bad Request           - Missing/blank/invalid input, or
--                                              the session token did not match
--                  403 Forbidden             - User account is not active
--                                              (check currently disabled -
--                                              see flagged item 12c)
--                  404 Not Found             - User, society, or document
--                                              type not found
--                  409 Conflict              - Document already pending review
--                                              or rejected
--                  500 Internal Server Error - Unexpected/unhandled error
--
-- =============================================
-- CHANGE LOG
-- ---------------------------------------------
-- 1.  BUG: undeclared @UID_Enc and GOTO to a non-existent label. Replaced by
--     the "IF @ErrorMsg IS NULL" guarded-chain style.
-- 2.  BUG: existing-document lock/check filtered on the raw @user_id instead
--     of @DecryptedUID. Now uses @DecryptedUID.
-- 3.  BUG: @document_id was INT but holds a VARCHAR(10) code. Retyped.
-- 4.  BUG: mixed JSON key casing ("session_token"). Now "sessionToken".
-- 5.  Typo fixed: "Process Declained!" -> "Process declined."
-- 6.  Normalized formatting (uppercase keywords, 4-space indentation).
-- 7.  @token and @updated_versions moved to the top-of-procedure DECLARE block.
-- 8.  HTTP status codes reviewed and confirmed.
-- 9.  TRY/CATCH + explicit transaction + SET XACT_ABORT ON.
-- 10. Spell-checked comments and messages.
-- 11. BUG: user_type was looked up inside the INSERT with an isactive filter
--     and returned NULL for inactive users (NOT NULL column -> opaque 500).
--     @user_type is now resolved up front and rejected with 400 if NULL.
-- 12. Flagged for review (NOT changed):
--     a. @PassPhrase is hardcoded ('KTS'); move to a secured source.
--     b. No separate authentication beyond the session token match; confirm
--        whether further checks are needed.
--     c. Section 6 (active-status check) is commented out.
--     d. First-time insert sets is_active = 'P' immediately; confirm workflow.
--     e. "sessionToken" (re-encrypted registration token) is returned to the
--        caller; confirm this is intended to be client-visible.
--     f. The CATCH block returns ERROR_MESSAGE() to the caller; consider
--        logging it against a correlation id and returning a generic message.
-- 13. [2026-10-07] BUG (Msg 257): @doc_url was changed to VARBINARY(MAX), but
--     the sanitize step ran LTRIM/RTRIM/ISNULL(...,'') on it (varchar results
--     cannot be implicitly converted to varbinary), and the later
--     "@doc_url = ''" check had the same problem. Removed the text trimming
--     for @doc_url and replaced the empty check with
--     "@doc_url IS NULL OR DATALENGTH(@doc_url) = 0".
--     Also removed the unused @OtpKeyBin variable and corrected the header /
--     section 4 comments: @user_id is the plain registration token, not
--     base64 ciphertext.
-- 14. [2026-10-12] General success now returns 201 for both insert and
--     re-upload (previously re-upload returned 200). A "3 or more documents"
--     rule overriding the status to 202 was added. SUPERSEDED by item 15.
-- 15. [2026-10-13] The 202 rule is now based on mandatory documents instead of
--     a fixed count of 3. Before COMMIT (so the document just uploaded is
--     included), the procedure checks that every row in Niv_KYC_Document_Master
--     matching user_type = @user_type, kyc_for = 'T',
--     country_code = @user_country and is_mandatory = 'Y' has a matching
--     NIV_User_KYC_Documents row (same user_id and soc_id) with status 'A' or
--     'P'. If so (and at least one mandatory document is configured) the status
--     is 202, otherwise 201. Extra optional documents do not affect the result.
--     Set-based check; no STRING_AGG / STRING_SPLIT.
--     BUG: the @user_country block previously sat after the validation-error
--     RETURN inside "IF @ErrorMsg IS NOT NULL", so it never ran, and it
--     filtered on isactive = 'A'. It now runs when @ErrorMsg IS NULL (after
--     section 8), has no isactive filter, and defaults to 'ALL'.
--     Removed the unused @kyc_doc_count variable.
--     When the status is 202 the success message is now
--     'All KYC documents uploaded successfully. Awaiting admin review.'
--     instead of the per-document upload / re-upload message.
--     Flagged: kyc_for = 'T' is hardcoded; the master query has no
--     is_active = 'A' filter (add one if retired document types should not
--     block 202); country_code = 'ALL' matches only master rows explicitly
--     marked 'ALL' (non-IN users are not also checked against 'IN' rows).
-- =============================================
CREATE   PROCEDURE [dbo].[USP_User_KYC_Upload]
    @user_id   VARCHAR(MAX),      -- Plain registration session token; resolved below into @DecryptedUID
    @doc_id    VARCHAR(10),
    @doc_url   VARBINARY(MAX),    -- Document content (binary)
    @ipadd     VARCHAR(MAX),
    @useragent VARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;  -- Ensures the transaction auto-rolls back on error
    -----------------------------------------------------------------------
    -- 1. Variable Declaration
    -----------------------------------------------------------------------
    DECLARE @ErrorMsg        VARCHAR(500) = NULL;   -- Validation/runtime error message, if any
    DECLARE @ErrorCode       INT          = NULL;   -- HTTP status code for error responses
    DECLARE @doc_exists      BIT          = 0;      -- 1 = a document row already exists for this user/society/doc type
    DECLARE @new_version     INT          = 1;
    DECLARE @action          VARCHAR(10)  = NULL;   -- 'inserted' | 'updated'
    DECLARE @http_status     INT          = 201;    -- Default success status (Created)
    DECLARE @PassPhrase      VARCHAR(100) = 'KTS';  -- Symmetric passphrase used to decrypt stored session tokens
    DECLARE @DecryptedUID    BIGINT       = NULL;   -- Resolved numeric user id, used for all downstream logic
    DECLARE @document_id     VARCHAR(10)  = NULL;   -- Most recent matching document row's document type code
    DECLARE @document_status VARCHAR(20)  = NULL;   -- Most recent matching document row's status ('P'/'R'/etc.)
    DECLARE @document_state  VARCHAR(20)  = NULL;   -- Most recent matching document row's is_active flag
    DECLARE @document_name   VARCHAR(500) = NULL;   -- Display name resolved from Niv_KYC_Document_Master
    DECLARE @soc_id          BIGINT       = NULL;   -- Society id resolved from the user's own record
    DECLARE @user_type       VARCHAR(50)  = NULL;   -- Resolved from the user's own record; required (NOT NULL) on insert
    DECLARE @user_country    VARCHAR(20)  = NULL;   -- 'IN' (mobile country code +91) or 'ALL'; used for the mandatory-document check
    DECLARE @token           VARCHAR(MAX) = NULL;   -- Freshly generated/re-encrypted registration token
    declare @usertype varchar(10)
    DECLARE @updated_versions TABLE (version INT);  -- Captures OUTPUT INSERTED.version from the re-upload UPDATE
    -----------------------------------------------------------------------
    -- 2. Sanitize Inputs
    --    (@doc_url is VARBINARY: LTRIM/RTRIM are text functions and are not
    --     applied to it; it is validated with DATALENGTH below.)
    -----------------------------------------------------------------------
    SET @doc_id     = LTRIM(RTRIM(ISNULL(@doc_id, '')));
    SET @ipadd      = LTRIM(RTRIM(ISNULL(@ipadd, '')));
    SET @useragent  = LTRIM(RTRIM(ISNULL(@useragent, '')));
    -----------------------------------------------------------------------
    -- 3. Basic Parameter Validation
    -----------------------------------------------------------------------
    IF @user_id IS NULL OR LTRIM(RTRIM(@user_id)) = ''
    BEGIN
        SET @ErrorCode = 400;  -- Bad Request
        SET @ErrorMsg  = 'Provide valid user details.';
    END
    ELSE IF @doc_id = ''
    BEGIN
        SET @ErrorCode = 400;  -- Bad Request
        SET @ErrorMsg  = 'Provide the document details.';
    END
    ELSE IF @doc_url IS NULL OR DATALENGTH(@doc_url) = 0
    BEGIN
        SET @ErrorCode = 400;  -- Bad Request
        SET @ErrorMsg  = 'Provide the document.';
    END
    ELSE IF @ipadd = ''
    BEGIN
        SET @ErrorCode = 400;  -- Bad Request
        SET @ErrorMsg  = 'Process declined.';
    END
    ELSE IF @useragent = ''
    BEGIN
        SET @ErrorCode = 400;  -- Bad Request
        SET @ErrorMsg  = 'Process declined.';
    END
    -----------------------------------------------------------------------
    -- 4. Resolve User Id from the registration session token
    --
    -- @user_id is the plain session token (data.registrationToken). It is
    -- matched against the stored, passphrase-encrypted session_token, and
    -- the matching row's uid is used as the resolved numeric user id.
    -- Guarded by "IF @ErrorMsg IS NULL" so it never runs (and never masks)
    -- an earlier basic-validation failure.
    -----------------------------------------------------------------------
    IF @ErrorMsg IS NULL
    BEGIN
        SELECT TOP (1) @DecryptedUID = uid
        FROM   dbo.NIV_User_Registration_Token WITH (NOLOCK)
        WHERE  CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, session_token)) = @user_id;
        IF @DecryptedUID IS NULL
        BEGIN
            SET @ErrorCode = 400;  -- Bad Request
            SET @ErrorMsg  = 'Invalid UID.';
        END
    END
    -----------------------------------------------------------------------
    -- 5. Validate User
    -----------------------------------------------------------------------
    IF @ErrorMsg IS NULL
       AND NOT EXISTS
       (
           SELECT 1
           FROM Niv_Users WITH (NOLOCK)
           WHERE id = @DecryptedUID
       )
    BEGIN
        SET @ErrorCode = 404;  -- Not Found
        SET @ErrorMsg  = 'User not found.';
    END
    IF @ErrorMsg IS NULL
    BEGIN
        SELECT
            @soc_id    = soc_id,
            @user_type = user_type
        FROM Niv_Users WITH (NOLOCK)
        WHERE id = @DecryptedUID;
        IF @user_type IS NULL
        BEGIN
            SET @ErrorCode = 400;  -- Bad Request
            SET @ErrorMsg  = 'Unable to determine user type for this user.';
        END
    END
    -----------------------------------------------------------------------
    -- 6. Validate User Active Status
    -- (Disabled - see flagged item 12c in the change log above.)
    -----------------------------------------------------------------------
    --IF @ErrorMsg IS NULL
    --   AND NOT EXISTS
    --   (
    --       SELECT 1
    --       FROM Niv_Users WITH (NOLOCK)
    --       WHERE id = @DecryptedUID
    --         AND isactive = 'A'
    --   )
    --BEGIN
    --    SET @ErrorCode = 403;  -- Forbidden
    --    SET @ErrorMsg  = 'User account is not active.';
    --END
    -----------------------------------------------------------------------
    -- 7. Validate Society
    -----------------------------------------------------------------------
    IF @ErrorMsg IS NULL
       AND NOT EXISTS
       (
           SELECT 1
           FROM Niv_Society_Registrations WITH (NOLOCK)
           WHERE soc_id = @soc_id
       )
    BEGIN
        SET @ErrorCode = 404;  -- Not Found
        SET @ErrorMsg  = 'Society not found.';
    END
    -----------------------------------------------------------------------
    -- 8. Validate Document Master
    -----------------------------------------------------------------------
    IF @ErrorMsg IS NULL
    BEGIN
        SELECT TOP (1)
            @document_name = document_name
        FROM Niv_KYC_Document_Master WITH (NOLOCK)
        WHERE document_name_id = @doc_id
          AND is_active = 'A';
        IF @document_name IS NULL
        BEGIN
            SET @ErrorCode = 404;  -- Not Found
            SET @ErrorMsg  = 'Document type not found or inactive.';
        END
    END
    -----------------------------------------------------------------------
    -- 8a. Resolve User Country (used by the mandatory-document check)
    --
    -- +91 -> 'IN', anything else -> 'ALL'. No isactive filter, so users who
    -- are still mid-registration are resolved correctly.
    -----------------------------------------------------------------------
    IF @ErrorMsg IS NULL
    BEGIN
        SELECT @user_country = CASE WHEN mobile_Country_Code = '+91' THEN 'IN' ELSE 'ALL' END,
        @usertype = user_type 
        FROM   Niv_Users WITH (NOLOCK)
        WHERE  id = @DecryptedUID;
        SET @user_country = ISNULL(@user_country, 'ALL');
    END
    -----------------------------------------------------------------------
    -- 9. Validate Current Document State
    --
    -- The most recent version is selected deterministically via
    -- TOP (1) ... ORDER BY version DESC, and the whole block is guarded
    -- by "IF @ErrorMsg IS NULL" so it can never mask an earlier
    -- validation error.
    -----------------------------------------------------------------------
    IF @ErrorMsg IS NULL
    BEGIN
        SELECT TOP (1)
            @document_id     = document_name_id,
            @document_status = status,
            @document_state  = is_active
        FROM NIV_User_KYC_Documents WITH (NOLOCK)
        WHERE user_id = @DecryptedUID
          AND soc_id = @soc_id
          AND document_name_id = @doc_id
        ORDER BY version DESC;
        IF @document_status = 'P'
        BEGIN
            SET @ErrorCode = 409;  -- Conflict
            SET @ErrorMsg = CONCAT(
                ISNULL(@document_name, 'This document'),
                ' is in pending state. Please wait for admin''s action.'
            );
        END
        ELSE IF @document_status = 'R'
        BEGIN
            SET @ErrorCode = 409;  -- Conflict
            SET @ErrorMsg = CONCAT(
                ISNULL(@document_name, 'This document'),
                ' is in rejected state. Upload again.'
            );
        END
    END
    -----------------------------------------------------------------------
    -- 10. Return Validation Error
    -----------------------------------------------------------------------
    IF @ErrorMsg IS NOT NULL
    BEGIN
        SELECT
            CAST(0 AS BIT)               AS [success],
            @ErrorCode                   AS [statusCode],
            @ErrorMsg                    AS [message],
            CAST(NULL AS NVARCHAR(MAX))  AS [data]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
        RETURN;
    END
    -----------------------------------------------------------------------
    -- 11. Insert or Re-upload User KYC Document (transactional)
    -----------------------------------------------------------------------
    BEGIN TRY
        BEGIN TRANSACTION;
        -------------------------------------------------------------------
        -- Lock and check existing document
        -------------------------------------------------------------------
        SET @doc_exists = 0;
        SELECT TOP (1)
            @doc_exists = 1
        FROM NIV_User_KYC_Documents WITH (UPDLOCK, HOLDLOCK, ROWLOCK)
        WHERE user_id = @DecryptedUID
          AND soc_id = @soc_id
          AND document_name_id = @doc_id;
        -------------------------------------------------------------------
        -- New Document Upload
        -------------------------------------------------------------------
        IF @doc_exists = 0
        BEGIN
            INSERT INTO NIV_User_KYC_Documents
            (
                user_id,
                soc_id,
                document_name_id,
                document_url,
                version,
                status,
                reject_reason,
                uploaded_on,
                reviewed_on,
                approved_on,
                updated_on,
                approved_by,
                approver_name,
                is_active,
                user_type
            )
            VALUES
            (
                @DecryptedUID,
                @soc_id,
                @doc_id,
                @doc_url,
                1,
                'P',
                'N.A.',
                GETDATE(),
                NULL,
                NULL,
                GETDATE(),
                NULL,
                'N.A.',
                'P',
                @user_type
            );
            SET @token = 'NIV_UR_' + CONVERT(VARCHAR(20), @DecryptedUID) + '_'
                       + FORMAT(GETDATE(), 'yyyyMMddHHmmssffffff');
            UPDATE dbo.NIV_User_Registration_Token WITH (ROWLOCK)
            SET    session_token = ENCRYPTBYPASSPHRASE(@PassPhrase, @token),
                   current_step  = 'UKYC',
                   updated_on    = GETDATE(),
                   expires_at    = DATEADD(DAY, 10, GETDATE()),
                   ip_address    = @ipadd,
                   user_agent    = @useragent
            WHERE  uid = @DecryptedUID;
            SET @action      = 'inserted';
            SET @new_version = 1;
            SET @http_status = 201;  -- Created (general success)
        END
        -------------------------------------------------------------------
        -- Re-upload Existing Document
        -------------------------------------------------------------------
        ELSE
        BEGIN
            UPDATE NIV_User_KYC_Documents WITH (ROWLOCK)
            SET
                document_url  = @doc_url,
                version       = ISNULL(version, 0) + 1,
                status        = 'P',
                reject_reason = 'N.A.',
                uploaded_on   = GETDATE(),
                updated_on    = GETDATE(),
                reviewed_on   = NULL,
                approved_on   = NULL,
                approved_by   = NULL,
                approver_name = 'N.A.',
                is_active     = 'P'
            OUTPUT INSERTED.version
            INTO @updated_versions (version)
            WHERE user_id = @DecryptedUID
              AND soc_id = @soc_id
              AND document_name_id = @doc_id;
            SELECT TOP (1)
                @new_version = version
            FROM @updated_versions
            ORDER BY version DESC;
            SET @token = 'NIV_UR_' + CONVERT(VARCHAR(20), @DecryptedUID) + '_'
                       + FORMAT(GETDATE(), 'yyyyMMddHHmmssffffff');
            UPDATE dbo.NIV_User_Registration_Token WITH (ROWLOCK)
            SET    session_token = ENCRYPTBYPASSPHRASE(@PassPhrase, @token),
                   current_step  = 'UKYC',
                   updated_on    = GETDATE(),
                   expires_at    = DATEADD(DAY, 10, GETDATE()),
                   ip_address    = @ipadd,
                   user_agent    = @useragent
            WHERE  uid = @DecryptedUID;
            SET @action      = 'updated';
            SET @http_status = 201;  -- Created (general success)
        END
        -------------------------------------------------------------------
        -- Override status code to 202 once every mandatory KYC document for
        -- this user's type and country has an Approved/Pending row
        -- (includes the document just uploaded).
        -------------------------------------------------------------------
        IF EXISTS
           (
               SELECT 1
               FROM   Niv_KYC_Document_Master m WITH (NOLOCK)
               WHERE  m.user_type    = 'U'
                 AND  m.kyc_for      = @user_type
                 AND  m.country_code = @user_country
                 AND  m.is_mandatory = 'Y'
           )
           AND NOT EXISTS
           (
               SELECT 1
               FROM   Niv_KYC_Document_Master m WITH (NOLOCK)
               WHERE  m.user_type    = 'U'
                 AND  m.kyc_for      = @user_type
                 AND  m.country_code = @user_country
                 AND  m.is_mandatory = 'Y'
                 AND  NOT EXISTS
                 (
                     SELECT 1
                     FROM   NIV_User_KYC_Documents d WITH (NOLOCK)
                     WHERE  d.user_id          = @DecryptedUID
                       AND  d.soc_id           = @soc_id
                       AND  d.document_name_id = m.document_name_id
                       AND  d.status IN ('A', 'P')
                 )
           )
        BEGIN
            SET @http_status = 202;  -- Accepted: all mandatory docs submitted, pending admin review
        END
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SELECT
            CAST(0 AS BIT)               AS [success],
            500                           AS [statusCode],
            ERROR_MESSAGE()               AS [message],
            CAST(NULL AS NVARCHAR(MAX))   AS [data]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
        RETURN;
    END CATCH;
    -----------------------------------------------------------------------
    -- 12. Success Response
    -----------------------------------------------------------------------
    SELECT
        CAST(1 AS BIT) AS [success],
        @http_status   AS [statusCode],
        CASE
            WHEN @http_status = 202
                THEN 'All KYC documents uploaded successfully. Awaiting admin review.'
            WHEN @action = 'inserted'
                THEN 'User KYC document uploaded successfully.'
            WHEN @action = 'updated'
                THEN 'User KYC document re-uploaded successfully.'
            ELSE
                'User KYC document processed successfully.'
        END AS [message],
        JSON_QUERY
        (
            (
                SELECT
                    @token         AS [sessionToken],
                    @document_name AS [documentName],
                    @new_version   AS [version],
                    @action        AS [actionPerformed]
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
            )
        ) AS [data]
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
END
GO
