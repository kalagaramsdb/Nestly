/****** Object:  StoredProcedure [dbo].[USP_User_KYC_Document_Re_Upload]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================================================
-- Procedure:    USP_User_KYC_Document_Re_Upload
-- Author:       Venkatesh Battina
-- Create date:  2026-09-23
-- Description:  Allows a user to re-upload a previously submitted KYC document.
--               Validates and resolves the user session token, validates the
--               user / society / document type, confirms a prior submission
--               exists (a re-upload requires one), blocks the action while the
--               prior submission is still pending admin review, and then
--               updates the latest-version record with the new file, bumping
--               its version and resetting it to 'Pending'.
--
-- Parameters:
--   @user_id    VARCHAR(MAX) - Session token used to resolve the numeric user id
--   @doc_id     VARCHAR(10)  - KYC document type code (Niv_KYC_Document_Master.document_name_id)
--   @doc_url    VARBINARY(MAX) - Binary content of the newly re-uploaded document file
--   @ipaddress  VARCHAR(MAX) - Caller IP address, stored against the refreshed session token
--   @useragent  VARCHAR(MAX) - Caller user agent, stored against the refreshed session token
--
-- Returns:      Single-row JSON envelope:
--               {
--                 "success":    true | false,
--                 "statusCode": <HTTP status code>,
--                 "message":    "<human readable message>",
--                 "data":       { ... } | null,
--                 "error":      { "code": "<MACHINE_READABLE_CODE>" } | null,
--                 "timestamp":  "<ISO 8601 UTC>"
--               }
--
-- HTTP status codes used:
--   200 OK                    - Document re-uploaded successfully
--   400 Bad Request           - Missing/invalid input (session token, document id or document url)
--   401 Unauthorized          - Session token is invalid or expired
--   404 Not Found             - User / society / document type / existing document not found
--   409 Conflict              - Document is pending admin review, or a concurrent update
--                               prevented the re-upload from being applied
--   500 Internal Server Error - Unexpected error (transaction rolled back)
-- -----------------------------------------------------------------------------
-- Change Log:
--   Date          Author               Description
--   ------------  -------------------  ---------------------------------------------------
--   2026-09-23    Venkata Ramana       Initial creation.
--   2026-09-23    Venkata Ramana       * Fixed procedure name typo (Documnet -> Document).
--                                      * Fixed missing responses on error paths and on
--                                        the success path.
--                                      * Returns 404 when no prior document exists.
--                                      * Added TRY/CATCH with BEGIN/COMMIT/ROLLBACK.
--                                      * Added post-UPDATE row count check.
--   2026-09-25    Venkata Ramana       * Captured @@ROWCOUNT immediately after the document
--                                        UPDATE; restricted UPDATE to the latest version.
--                                      * Removed unused variables; hid raw ERROR_MESSAGE().
--                                      * Changed invalid session from 400 to 401.
--                                      * Added SET XACT_ABORT ON and timestamp field.
--   2026-10-08    Venkata Ramana       * BUG FIX: @doc_url is VARBINARY(MAX), but it was being
--                                        passed through LTRIM/RTRIM and assigned back into
--                                        the binary variable, which converts it to text and
--                                        corrupts the content. The trim was removed and the
--                                        empty check now uses IS NULL / DATALENGTH = 0.
--                                      * BUG FIX: FOR JSON PATH omits NULL values by default,
--                                        so "data" was missing from every error response.
--                                        Added INCLUDE_NULL_VALUES.
--                                      * BUG FIX: removed NOLOCK from the KYC document read
--                                        used for the pending-status decision (dirty reads).
--                                        The UPDATE now also re-checks status <> 'P', so two
--                                        simultaneous re-uploads cannot both succeed.
--                                      * BUG FIX: NULL version rows never matched
--                                        "version = @target_version". Now compared using
--                                        ISNULL(version, 0).
--                                      * BUG FIX: session lookup did not check expiry and
--                                        could match multiple rows. It now ignores expired
--                                        tokens and takes the most recent match only.
--                                      * Merged every response into a single exit point;
--                                        the concurrent-update and 500 paths no longer
--                                        build their own responses.
--                                      * Response restructured to the standard envelope
--                                        (success, statusCode, message, data, error,
--                                        timestamp) with camelCase keys, a machine-readable
--                                        error.code, and an ISO 8601 UTC timestamp.
--                                        NOTE: data keys changed from snake_case to
--                                        camelCase; update API consumers accordingly.
--                                      * Clearer, corrected user-facing messages; invalid
--                                        and expired sessions return one generic message.
--                                      * Schema-qualified all objects (dbo.) and normalized
--                                        indentation, keyword casing and comments.
-- =============================================================================
CREATE PROCEDURE [dbo].[USP_User_KYC_Document_Re_Upload]
    @user_id   VARCHAR(MAX),  -- Session token; resolved below into @DecryptedUID
    @doc_id    VARCHAR(10),
    @doc_url   VARBINARY(MAX),  -- Binary content of the document
    @ipaddress VARCHAR(MAX),
    @useragent VARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    -------------------------------------------------------------------------
    -- 1. Declarations
    -------------------------------------------------------------------------
    DECLARE @ErrorCode       INT           = NULL;   -- HTTP status code for error responses
    DECLARE @ErrorType       VARCHAR(50)   = NULL;   -- Machine-readable error code
    DECLARE @ErrorMsg        VARCHAR(500)  = NULL;   -- User-facing error message
    DECLARE @PassPhrase      VARCHAR(100)  = 'KTS';  -- Passphrase used to decrypt session_token
    DECLARE @DecryptedUID    BIGINT        = NULL;   -- Resolved numeric user id
    DECLARE @soc_id          BIGINT        = NULL;
    DECLARE @document_name   VARCHAR(500)  = NULL;   -- Display name from Niv_KYC_Document_Master
    DECLARE @document_status VARCHAR(20)   = NULL;   -- Status of the latest existing document row
    DECLARE @doc_exists      BIT           = 0;      -- 1 = a prior document row exists
    DECLARE @target_version  INT           = NULL;   -- Version of the row being re-uploaded (latest)
    DECLARE @new_version     INT           = NULL;   -- Version after the update
    DECLARE @RowsAffected    INT           = 0;      -- Row count of the KYC document UPDATE only
    DECLARE @token           VARCHAR(MAX)  = NULL;   -- New session token issued on success
    DECLARE @Now             DATETIME      = GETDATE();
    DECLARE @Timestamp       VARCHAR(30)   = CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z';
    DECLARE @updated_versions TABLE (version INT);
    SET @user_id = LTRIM(RTRIM(ISNULL(@user_id, '')));
    SET @doc_id  = LTRIM(RTRIM(ISNULL(@doc_id, '')));
    -------------------------------------------------------------------------
    -- 2. Basic parameter validation
    -------------------------------------------------------------------------
    IF @user_id = ''
    BEGIN
        SET @ErrorCode = 400;
        SET @ErrorType = 'USER_TOKEN_REQUIRED';
        SET @ErrorMsg  = 'User session token is required.';
    END
    ELSE IF @doc_id = ''
    BEGIN
        SET @ErrorCode = 400;
        SET @ErrorType = 'DOCUMENT_ID_REQUIRED';
        SET @ErrorMsg  = 'Document type is required.';
    END
    ELSE IF @doc_url IS NULL OR DATALENGTH(@doc_url) = 0
    BEGIN
        SET @ErrorCode = 400;
        SET @ErrorType = 'DOCUMENT_URL_REQUIRED';
        SET @ErrorMsg  = 'Document file is required.';
    END
    -------------------------------------------------------------------------
    -- 3. Resolve user id from the session token (ignores expired tokens)
    -------------------------------------------------------------------------
    IF @ErrorMsg IS NULL
    BEGIN
        SELECT TOP (1)
            @DecryptedUID = uid
        FROM   dbo.NIV_User_Registration_Token WITH (NOLOCK)
        WHERE  CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, session_token)) = @user_id
          AND  (expires_at IS NULL OR expires_at > @Now)
        ORDER BY updated_on DESC;
        IF @DecryptedUID IS NULL
        BEGIN
            SET @ErrorCode = 401;
            SET @ErrorType = 'INVALID_SESSION';
            SET @ErrorMsg  = 'Invalid or expired session.';
        END
    END
    -------------------------------------------------------------------------
    -- 4. Validate user exists and resolve society
    -------------------------------------------------------------------------
    IF @ErrorMsg IS NULL
    BEGIN
        SELECT @soc_id = soc_id
        FROM   dbo.Niv_Users WITH (NOLOCK)
        WHERE  id = @DecryptedUID;
        IF @@ROWCOUNT = 0
        BEGIN
            SET @ErrorCode = 404;
            SET @ErrorType = 'USER_NOT_FOUND';
            SET @ErrorMsg  = 'User not found.';
        END
    END
    -------------------------------------------------------------------------
    -- 5. Validate society exists
    -------------------------------------------------------------------------
    IF @ErrorMsg IS NULL
       AND NOT EXISTS (SELECT 1 FROM dbo.Niv_Society_Registrations WITH (NOLOCK) WHERE soc_id = @soc_id)
    BEGIN
        SET @ErrorCode = 404;
        SET @ErrorType = 'SOCIETY_NOT_FOUND';
        SET @ErrorMsg  = 'Society not found.';
    END
    -------------------------------------------------------------------------
    -- 6. Validate document type exists and is active
    -------------------------------------------------------------------------
    IF @ErrorMsg IS NULL
    BEGIN
        SELECT TOP (1)
            @document_name = document_name
        FROM   dbo.Niv_KYC_Document_Master WITH (NOLOCK)
        WHERE  document_name_id = @doc_id
          AND  is_active = 'A';
        IF @document_name IS NULL
        BEGIN
            SET @ErrorCode = 404;
            SET @ErrorType = 'DOCUMENT_TYPE_NOT_FOUND';
            SET @ErrorMsg  = 'Document type not found or inactive.';
        END
    END
    -------------------------------------------------------------------------
    -- 7. Locate the latest existing document record. A re-upload requires a
    --    prior submission. @target_version is reused in step 8 so the UPDATE
    --    touches only this row. No NOLOCK here: the status drives a decision.
    -------------------------------------------------------------------------
    IF @ErrorMsg IS NULL
    BEGIN
        SELECT TOP (1)
            @doc_exists      = 1,
            @document_status = status,
            @target_version  = version
        FROM   dbo.NIV_User_KYC_Documents
        WHERE  user_id          = @DecryptedUID
          AND  soc_id           = @soc_id
          AND  document_name_id = @doc_id
        ORDER BY version DESC;
        IF @doc_exists = 0
        BEGIN
            SET @ErrorCode = 404;
            SET @ErrorType = 'DOCUMENT_NOT_SUBMITTED';
            SET @ErrorMsg  = CONCAT(@document_name, ' has not been submitted yet; there is nothing to re-upload.');
        END
        ELSE IF @document_status = 'P'
        BEGIN
            SET @ErrorCode = 409;
            SET @ErrorType = 'DOCUMENT_PENDING_REVIEW';
            SET @ErrorMsg  = CONCAT(@document_name, ' is pending admin review. Please wait for the admin''s action.');
        END
    END
    -------------------------------------------------------------------------
    -- 8. Apply the re-upload inside an explicit transaction
    -------------------------------------------------------------------------
    IF @ErrorMsg IS NULL
    BEGIN
        BEGIN TRY
            BEGIN TRANSACTION;
            UPDATE dbo.NIV_User_KYC_Documents WITH (ROWLOCK)
            SET
                document_url  = @doc_url,
                version       = ISNULL(version, 0) + 1,
                status        = 'P',
                reject_reason = 'N.A.',
                uploaded_on   = @Now,
                updated_on    = @Now,
                reviewed_on   = NULL,
                approved_on   = NULL,
                approved_by   = NULL,
                approver_name = 'N.A.',
                is_active     = 'P'
            OUTPUT INSERTED.version INTO @updated_versions (version)
            WHERE  user_id             = @DecryptedUID
              AND  soc_id              = @soc_id
              AND  document_name_id    = @doc_id
              AND  ISNULL(version, 0)  = ISNULL(@target_version, 0)  -- exact row validated in step 7
              AND  ISNULL(status, '')  <> 'P';                       -- guards against a concurrent re-upload
            SET @RowsAffected = @@ROWCOUNT;  -- captured immediately
            IF @RowsAffected = 0
            BEGIN
                -- The row validated in step 7 changed before the update ran.
                ROLLBACK TRANSACTION;
                SET @ErrorCode = 409;
                SET @ErrorType = 'CONCURRENT_UPDATE';
                SET @ErrorMsg  = 'The document could not be re-uploaded because it was modified by another request. Please try again.';
            END
            ELSE
            BEGIN
                SET @token = 'NIV_UR_' + CONVERT(VARCHAR(20), @DecryptedUID) + '_'
                             + FORMAT(@Now, 'yyyyMMddHHmmssffffff');
                UPDATE dbo.NIV_User_Registration_Token WITH (ROWLOCK)
                SET
                    session_token = ENCRYPTBYPASSPHRASE(@PassPhrase, @token),
                    current_step  = 'UKYCR',
                    updated_on    = @Now,
                    expires_at    = DATEADD(DAY, 10, @Now),
                    ip_address    = @ipaddress,
                    user_agent    = @useragent
                WHERE  uid = @DecryptedUID;
                SELECT TOP (1)
                    @new_version = version
                FROM   @updated_versions
                ORDER BY version DESC;
                COMMIT TRANSACTION;
            END
        END TRY
        BEGIN CATCH
            IF @@TRANCOUNT > 0
                ROLLBACK TRANSACTION;
            -- Captured for server-side logging only; never returned to the caller.
            DECLARE @ErrNumber INT           = ERROR_NUMBER();
            DECLARE @ErrLine   INT           = ERROR_LINE();
            DECLARE @ErrDetail VARCHAR(MAX)  = ERROR_MESSAGE();
            -- TODO: INSERT @ErrNumber, @ErrLine, @ErrDetail into an error-log table.
            SET @token     = NULL;
            SET @ErrorCode = 500;
            SET @ErrorType = 'INTERNAL_ERROR';
            SET @ErrorMsg  = 'An unexpected error occurred while re-uploading the document. Please try again later.';
        END CATCH
    END
    -------------------------------------------------------------------------
    -- 9. Single response exit point
    -------------------------------------------------------------------------
    IF @ErrorMsg IS NOT NULL
    BEGIN
        SELECT
            CAST(0 AS BIT)                                                       AS [success],
            @ErrorCode                                                           AS [statusCode],
            @ErrorMsg                                                            AS [message],
            CAST(NULL AS NVARCHAR(MAX))                                          AS [data],
            JSON_QUERY((SELECT @ErrorType AS [code]
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER))                   AS [error],
            @Timestamp                                                           AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES;
        RETURN;
    END
    SELECT
        CAST(1 AS BIT)                                                           AS [success],
        200                                                                      AS [statusCode],
        CONCAT(@document_name, ' re-uploaded successfully.')                     AS [message],
        JSON_QUERY((SELECT
                        @token                           AS [sessionToken],
                        @doc_id                          AS [documentId],
                        @document_name                   AS [documentName],
                        @new_version                     AS [version],
                        'PENDING'                        AS [status],
                        'updated'                        AS [action],
                        CONVERT(VARCHAR(19), @Now, 126)  AS [uploadedOn]
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER))                       AS [data],
        CAST(NULL AS NVARCHAR(MAX))                                              AS [error],
        @Timestamp                                                               AS [timestamp]
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES;
END
GO
