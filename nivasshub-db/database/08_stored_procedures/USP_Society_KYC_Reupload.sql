/****** Object:  StoredProcedure [dbo].[USP_Society_KYC_Reupload]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  11/05/2026
-- Modified:     11/05/2026
-- Modified:     Venkata Ramana
-- Description:  Re-uploads a society KYC document whose LATEST version was
--               REJECTED by an admin. The procedure:
--                 1. Validates the input parameters.
--                 2. Validates the caller's session token (exists, has a
--                    society, not expired). The society is derived from the
--                    token; it is never supplied by the caller.
--                 3. Confirms the document type exists in
--                    Niv_KYC_Document_Master.
--                 4. Inside one transaction, locks the document's version
--                    history and confirms the latest version is rejected.
--                 5. Deactivates the rejected version (history is kept),
--                    inserts a new version with status 'P' (pending admin
--                    review), consumes the session token and writes an
--                    audit row to Niv_Admin_Audit_Logs.
--               Any unexpected error rolls back the transaction and is
--               recorded in Niv_Error_Log with a trace id that is also
--               returned to the caller.
--
-- Parameters:   @session_token  VARCHAR(MAX)  Society session token (required)
--               @doc_id         VARCHAR(10)   Document type id, numeric (required)
--               @doc_url        VARCHAR(MAX)  URL of the new file (required)
--               @ip_address     VARCHAR(45)   Caller IP, for audit (optional)
--               @user_agent     VARCHAR(500)  Caller user agent, for audit (optional)
--
-- Returns:      A single-row JSON object (the same shape for every outcome):
--               {
--                   "success"    : BIT,
--                   "statusCode" : INT,
--                   "message"    : VARCHAR,
--                   "errorCode"  : VARCHAR | NULL,   -- machine readable, NULL on success
--                   "data"       : { "documentName", "action", "version" } | NULL,
--                   "traceId"    : UNIQUEIDENTIFIER  -- same id as Niv_Error_Log.trace_id
--               }
--
-- HTTP status codes used:
--               201  Created       New version created (re-upload succeeded)
--               400  Bad Request   Missing or malformed input
--               401  Unauthorized  Session token invalid or expired
--               403  Forbidden     Token is not associated with a society
--               404  Not Found    Document type unknown, or never uploaded
--               409  Conflict      Latest version is not in rejected state
--               500  Server Error  Unexpected failure (details only in Niv_Error_Log)
--
-- Change Log:
--   2026-11-05  Venkata Ramana  Initial version. Created as the re-upload
--               companion of USP_Society_KYC_Upload, which blocks uploads
--               of rejected documents.
--
--               Bug fixes / improvements:
--                 1. The state check and the write now run inside one
--                    transaction under UPDLOCK/HOLDLOCK, so two concurrent
--                    re-uploads cannot both pass the "is rejected" check.
--                 2. The state check looks at the LATEST version only.
--                    (The upload SP picks the latest row that matches
--                    status IN ('P','R') OR is_active = 'N', which can pick
--                    a stale row.)
--                 3. All error responses now use FOR JSON ... INCLUDE_NULL_VALUES.
--                    Without it, "data": null was silently dropped, so
--                    success and error payloads had different shapes.
--                 4. The raw ERROR_MESSAGE() is no longer returned to the
--                    client (it leaks table and column names). The client
--                    gets a generic message plus a traceId; the details go
--                    to Niv_Error_Log.
--                 5. One response block at the end of the procedure instead
--                    of several copies (single exit point).
--                 6. Session expiry is checked with <= (a token that expires
--                    exactly now is expired) and now returns 401, not 410.
--                 7. A token with no society returns 403 (not 409).
--                 8. Added an NULL-safe status check (a NULL status is
--                    treated as "not rejected" instead of slipping through).
--                 9. Spelling corrected ("Cahnge" -> "Change", "indetation"
--                    -> indentation); consistent 4-space indentation.
--                10. Successful re-upload returns 201 Created (a new version
--                    resource is created), not 200.
--                11. Audit trail: successful re-uploads are written to
--                    Niv_Admin_Audit_Logs inside the same transaction, so
--                    the audit row and the data change commit or roll back
--                    together.
--                12. Error trail: errors in the CATCH block are written to
--                    Niv_Error_Log after the rollback (so the log row
--                    survives) in a nested TRY/CATCH, so a logging failure
--                    cannot mask the original error.
--
--               Normalization (BCNF) notes, see the end of this file:
--                 The procedure does not store anything that is derivable
--                 from another column, apart from the legacy placeholder
--                 columns that the table still requires. Recommended
--                 schema changes are listed in the footer.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Society_KYC_Reupload]
    @session_token VARCHAR(MAX),
    @doc_id        VARCHAR(10),
    @doc_url       varbinary(MAX),
    @ip_address    VARCHAR(45)  = NULL,
    @user_agent    VARCHAR(500) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    -----------------------------------------------------------------------
    -- Variables
    -----------------------------------------------------------------------
    -- Response / error state
    DECLARE @TraceId           UNIQUEIDENTIFIER = NEWID();
    DECLARE @ErrorMsg          VARCHAR(500)     = NULL;
    DECLARE @ErrorCode         INT              = NULL;   -- HTTP status code
    DECLARE @ErrorKey          VARCHAR(50)      = NULL;   -- machine readable code
    DECLARE @http_status       INT              = 201;
    -- Constants
    DECLARE @PassPhrase        VARCHAR(100)     = 'KTS';
    DECLARE @ProcName          NVARCHAR(400)    = OBJECT_NAME(@@PROCID);
    -- Niv_Admin_Audit_Logs.admin_user_id is NOT NULL. This flow has no
    -- admin (the caller is a society session), so 0 = "system / society
    -- self-service". Replace with a real system user id if you have one.
    DECLARE @SystemAdminId     BIGINT           = 21;
    -- Token
    DECLARE @token_id          BIGINT           = NULL;
    DECLARE @token_soc_id      VARCHAR(10)      = NULL;
    DECLARE @expires_at        DATETIME         = NULL;
    -- Resolved identifiers
    DECLARE @soc_id_bi         BIGINT           = NULL;
    DECLARE @doc_id_bi         BIGINT           = NULL;
    DECLARE @document_name     VARCHAR(200)     = NULL;
    -- Latest existing version (the rejected one)
    DECLARE @latest_version    INT              = NULL;
    DECLARE @latest_status     VARCHAR(20)      = NULL;
    DECLARE @old_doc_url       VARCHAR(MAX)     = NULL;
    DECLARE @old_reject_reason VARCHAR(500)     = NULL;
    -- New version
    DECLARE @new_version_int   INT              = NULL;
    DECLARE @new_version       VARCHAR(10)      = NULL;
    -- Audit
    DECLARE @old_value_json    NVARCHAR(MAX)    = NULL;
    DECLARE @new_value_json    NVARCHAR(MAX)    = NULL;
    -- Catch block capture
    DECLARE @err_number        INT              = NULL;
    DECLARE @err_message       NVARCHAR(4000)   = NULL;
    DECLARE @err_line          INT              = NULL;
       -- 21 = default admin used for society self-service audit entries
   --DECLARE @SystemAdminId BIGINT = 21;
    -----------------------------------------------------------------------
    -- 1. Sanitize inputs
    -----------------------------------------------------------------------
    SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
    SET @doc_id        = LTRIM(RTRIM(ISNULL(@doc_id, '')));
    --SET @doc_url       = LTRIM(RTRIM(ISNULL(@doc_url, '')));
    BEGIN TRY
        -------------------------------------------------------------------
        -- 2. Basic parameter validation (400 Bad Request)
        -------------------------------------------------------------------
        IF @session_token = ''
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorKey  = 'SESSION_TOKEN_REQUIRED';
            SET @ErrorMsg  = 'Access denied.';
        END
        ELSE IF @doc_id = ''
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorKey  = 'DOCUMENT_ID_REQUIRED';
            SET @ErrorMsg  = 'Provide the document details.';
        END
        ELSE IF @doc_url is null
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorKey  = 'DOCUMENT_URL_REQUIRED';
            SET @ErrorMsg  = 'Provide the document.';
        END;
        -------------------------------------------------------------------
        -- 3. doc_id must be numeric (document_name_id is BIGINT)
        -------------------------------------------------------------------
        IF @ErrorMsg IS NULL
        BEGIN
            SET @doc_id_bi = TRY_CAST(@doc_id AS BIGINT);
            IF @doc_id_bi IS NULL
            BEGIN
                SET @ErrorCode = 400;
                SET @ErrorKey  = 'DOCUMENT_ID_INVALID';
                SET @ErrorMsg  = 'Invalid document details.';
            END
        END;
        -------------------------------------------------------------------
        -- 4. Resolve and validate the session token.
        --    The society is taken from the token, never from the caller.
        -------------------------------------------------------------------
        IF @ErrorMsg IS NULL
        BEGIN
            SELECT TOP (1)
                @token_id     = id,
                @token_soc_id = society_id,
                @expires_at   = expires_at
            FROM Niv_Society_Tokens WITH (NOLOCK)
            WHERE CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, token))
                  = @session_token;
            IF @token_id IS NULL
            BEGIN
                SET @ErrorCode = 401;
                SET @ErrorKey  = 'SESSION_INVALID';
                SET @ErrorMsg  = 'Invalid session token.';
            END
            ELSE IF @expires_at <= GETDATE()
            BEGIN
                SET @ErrorCode = 401;
                SET @ErrorKey  = 'SESSION_EXPIRED';
                SET @ErrorMsg  = 'Session expired.';
            END
            ELSE IF @token_soc_id IS NULL
            BEGIN
                SET @ErrorCode = 403;
                SET @ErrorKey  = 'SESSION_NO_SOCIETY';
                SET @ErrorMsg  = 'Session token is not associated with any society.';
            END
            ELSE
            BEGIN
                SET @soc_id_bi = TRY_CAST(@token_soc_id AS BIGINT);
                IF @soc_id_bi IS NULL
                BEGIN
                    SET @ErrorCode = 403;
                    SET @ErrorKey  = 'SESSION_SOCIETY_INVALID';
                    SET @ErrorMsg  = 'Unable to resolve the society associated with this session.';
                END
            END
        END;
        -------------------------------------------------------------------
        -- 5. Document type must exist in the master list (404)
        -------------------------------------------------------------------
        IF @ErrorMsg IS NULL
        BEGIN
            SELECT TOP (1)
                @document_name = document_name
            FROM Niv_KYC_Document_Master WITH (NOLOCK)
            WHERE document_name_id = @doc_id_bi
              and user_type = 'S' and kyc_for = 'S'
              AND is_active = 'A';
            IF @document_name IS NULL
            BEGIN
                SET @ErrorCode = 404;
                SET @ErrorKey  = 'DOCUMENT_TYPE_NOT_FOUND';
                SET @ErrorMsg  = 'Document type not found.';
            END
        END;
        -------------------------------------------------------------------
        -- 6. Transactional section: state check + write
        -------------------------------------------------------------------
        IF @ErrorMsg IS NULL
        BEGIN
            BEGIN TRANSACTION;
            -- Locking read of the LATEST version, so the state check
            -- cannot race with a concurrent upload or re-upload
            SELECT TOP (1)
                @latest_version    = TRY_CAST(version AS INT),
                @latest_status     = status,
                @old_doc_url       = document_url,
                @old_reject_reason = reject_reason
            FROM NIV_Society_KYC_Documents WITH (UPDLOCK, HOLDLOCK)
            WHERE document_name_id = @doc_id_bi
              AND soc_id = @soc_id_bi
            ORDER BY TRY_CAST(version AS INT) DESC;
            IF @latest_version IS NULL
            BEGIN
                SET @ErrorCode = 404;
                SET @ErrorKey  = 'DOCUMENT_NOT_UPLOADED';
                SET @ErrorMsg  = CONCAT(@document_name, ' has not been uploaded yet. Upload it first.');
            END
            ELSE IF @latest_status = 'P'
            BEGIN
                SET @ErrorCode = 409;
                SET @ErrorKey  = 'DOCUMENT_PENDING';
                SET @ErrorMsg  = CONCAT(@document_name, ' is in pending state. Please wait for admin''s action.');
            END
            ELSE IF ISNULL(@latest_status, '') <> 'R'
            BEGIN
                SET @ErrorCode = 409;
                SET @ErrorKey  = 'DOCUMENT_NOT_REJECTED';
                SET @ErrorMsg  = CONCAT(@document_name, ' is not in rejected state. Re-upload is not allowed.');
            END
            else if ISNULL(@latest_status, '') = 'A'
            BEGIN
                SET @ErrorCode = 409;
                SET @ErrorKey  = 'DOCUMENT_NOT_REJECTED';
                SET @ErrorMsg  = CONCAT(@document_name, ' is already approved.');
            END
            IF @ErrorMsg IS NOT NULL
            BEGIN
                -- Nothing was written; release the locks
                ROLLBACK TRANSACTION;
            END
            ELSE
            BEGIN
                SET @new_version_int = @latest_version + 1;
                SET @new_version     = CONVERT(VARCHAR(10), @new_version_int);
                -- Deactivate the rejected version (history is preserved)
                UPDATE NIV_Society_KYC_Documents
                SET
                    is_active  = 'N',
                    updated_on = GETDATE()
                WHERE soc_id = @soc_id_bi
                  AND document_name_id = @doc_id_bi
                  AND is_active = 'A';
                -- Insert the new version, back to pending for admin review
                INSERT INTO NIV_Society_KYC_Documents
                (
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
                    is_active
                )
                VALUES
                (
                    @soc_id_bi,
                    @doc_id_bi,
                    @doc_url,
                    @new_version,
                    'P',
                    'N.A.',
                    GETDATE(),
                    NULL,
                    NULL,
                    GETDATE(),
                    @SystemAdminId,
                    'N.A.',
                    'A'
                );
                -- Consume the session token so it cannot be replayed
                UPDATE Niv_Society_Tokens
                SET status = 'U'
                WHERE id = @token_id
                  AND status = 'P';
                -- Audit trail (same transaction as the data change)
                SET @old_value_json =
                (
                    SELECT
                        @latest_version    AS [version],
                        @latest_status     AS [status],
                        @old_doc_url       AS [documentUrl],
                        @old_reject_reason AS [rejectReason]
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                );
                SET @new_value_json =
                (
                    SELECT
                        @new_version_int AS [version],
                        'P'              AS [status],
                        @doc_url         AS [documentUrl]
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                );
                -- entity_id = document type id. Swap to the document row's
                -- primary key if NIV_Society_KYC_Documents has an identity
                -- column (e.g. SCOPE_IDENTITY()).
                INSERT INTO Niv_Admin_Audit_Logs
                (
                    admin_user_id,
                    society_id,
                    action,
                    module_name,
                    entity_type,
                    entity_id,
                    old_value_json,
                    new_value_json,
                    ip_address,
                    user_agent,
                    created_at
                )
                VALUES
                (
                    @SystemAdminId,
                    @soc_id_bi,
                    'REUPLOAD',
                    'SOCIETY_KYC',
                    'SOCIETY_KYC_DOCUMENT',
                    @doc_id_bi,
                    @old_value_json,
                    @new_value_json,
                    @ip_address,
                    @user_agent,
                    GETDATE()
                );
                COMMIT TRANSACTION;
                SET @http_status = 201;
            END
        END;
    END TRY
    BEGIN CATCH
        -- Capture error details first (they are lost once other statements run)
        SET @err_number  = ERROR_NUMBER();
        SET @err_message = ERROR_MESSAGE();
        SET @err_line    = ERROR_LINE();
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        -- Log after the rollback so the log row survives.
        -- Nested TRY/CATCH: a logging failure must not hide the original error.
        BEGIN TRY
            INSERT INTO Niv_Error_Log
            (
                trace_id,
                procedure_name,
                error_number,
                error_message,
                error_line,
                created_on
            )
            VALUES
            (
                @TraceId,
                @ProcName,
                @err_number,
                @err_message,
                @err_line,
                GETDATE()
            );
        END TRY
        BEGIN CATCH
            -- Intentionally swallowed; the caller still gets the 500 + traceId
        END CATCH;
        SET @ErrorCode = 500;
        SET @ErrorKey  = 'INTERNAL_ERROR';
        SET @ErrorMsg  = 'An unexpected error occurred. Please contact support with the trace id.';
    END CATCH;
    -----------------------------------------------------------------------
    -- 7. Single response point (same JSON shape for success and failure)
    -----------------------------------------------------------------------
    IF @ErrorMsg IS NOT NULL
    BEGIN
        SELECT
            CAST(0 AS BIT)              AS [success],
            @ErrorCode                  AS [statusCode],
            @ErrorMsg                   AS [message],
            @ErrorKey                   AS [errorCode],
            CAST(NULL AS NVARCHAR(MAX)) AS [data],
            @TraceId                    AS [traceId]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES;
    END
    ELSE
    BEGIN
        SELECT
            CAST(1 AS BIT) AS [success],
            @http_status   AS [statusCode],
            'Rejected document re-uploaded successfully. Sent for admin review.' AS [message],
            CAST(NULL AS VARCHAR(50)) AS [errorCode],
            JSON_QUERY(
                (
                    SELECT
                        @document_name AS [documentName],
                        'reuploaded'   AS [action],
                        @new_version   AS [version]
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                )
            ) AS [data],
            @TraceId AS [traceId]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES;
    END;
END
GO
