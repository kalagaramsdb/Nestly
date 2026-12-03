/****** Object:  StoredProcedure [dbo].[USP_Society_KYC_Upload]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  2026-08-22
-- Modified:     2026-11-11
-- Modified by:  Venkata Ramana
--
-- Description:  Uploads (inserts) or re-uploads (versions) a KYC document
--               for a society.
--
--               Upload rule: while the latest active version of the document
--               is pending ('P'), approved ('A') or rejected ('R'), a new
--               upload is refused with 409 (each with its own message).
--               A new version is accepted only when no version exists, or
--               the latest version has been deactivated ('N').
--
--               Processing order:
--                 1. Sanitize and validate input parameters.
--                 2. Resolve the session token (valid, unused, unexpired)
--                    and derive the society from it.
--                 3. Confirm the document type exists in the KYC master
--                    list for the society's country.
--                 4. Inside ONE transaction:
--                      a. (disabled) consume the session token,
--                      b. lock and read the latest version of the document,
--                      c. reject if the latest active version is pending
--                         ('P'), approved ('A') or rejected ('R'),
--                      d. deactivate the previous active version(s),
--                      e. insert the new version (status 'P', active 'A').
--                 5. Return a single JSON response envelope.
--
-- Parameters:   @session_token  VARCHAR(MAX)    Society session token (plain text).
--               @doc_id         VARCHAR(10)     Document type id (numeric string,
--                                               maps to document_name_id).
--               @doc_url        VARBINARY(MAX)  Document content (binary).
--
-- Tables used:  dbo.Niv_Society_Tokens          (read)
--               dbo.Niv_Society_Registrations   (read)
--               dbo.Niv_Country_List            (read)
--               dbo.Niv_KYC_Document_Master     (read)
--               dbo.NIV_Society_KYC_Documents   (read / update / insert)
--               dbo.Niv_Error_Log               (insert, on unexpected error only)
--
-- Returns:      A single-row JSON object (response envelope):
--               {
--                   "success"    : true | false,       -- outcome flag
--                   "statusCode" : INT,                -- HTTP status code
--                   "message"    : "text",             -- human readable message
--                   "data"       : { ... } | null,     -- payload (success only)
--                   "traceId"    : "GUID",             -- correlation id; matches
--                                                      -- trace_id in Niv_Error_Log
--                   "timestamp"  : "ISO-8601 UTC"
--               }
--
--               On success "data" is:
--               {
--                   "documentId"   : BIGINT,
--                   "documentName" : "text",
--                   "action"       : "inserted" | "updated",
--                   "version"      : "text"
--               }
--
-- HTTP status codes used:
--               201  Created       - new document / new version stored.
--               400  Bad Request   - missing or malformed input.
--               401  Unauthorized  - token missing, invalid, used or expired.
--               403  Forbidden     - token is not linked to any society.
--               404  Not Found     - document type not in the master list.
--               409  Conflict      - latest version is pending admin review,
--                                    already approved or rejected.
--               500  Server Error  - unexpected failure (details are written
--                                    to dbo.Niv_Error_Log, never returned).
--
-- Change Log:
--   2026-08-22  Venkata Ramana  Initial version (converted from the
--               user-level USP_Society_KYC_Upload that wrote to
--               NIV_User_KYC_Documents) to write to the society-level
--               table dbo.NIV_Society_KYC_Documents.
--   2026-09-22  Venkata Ramana  Removed @user_id and @soc_id as inputs;
--               the society is now derived from the session token
--               (Niv_Society_Tokens.society_id).
--   2026-11-11  Venkata Ramana  Refactor / hardening:
--                 1. BUG: A re-upload after the first re-upload was blocked
--                    forever. Old versions are set to is_active = 'N', and
--                    the old blocking query matched those rows
--                    ("inactive. Upload again"). Only the LATEST version is
--                    now evaluated, and an inactive latest version no longer
--                    blocks an upload.
--                 2. BUG: The pending check ran outside the transaction, so
--                    two concurrent uploads could both pass it. The check is
--                    now made inside the transaction under UPDLOCK/HOLDLOCK.
--                 3. BUG: Token status check was commented out while the
--                    token was still being consumed, so used tokens were
--                    accepted. Status 'P' is now validated, and consumption
--                    is verified with @@ROWCOUNT inside the transaction
--                    (prevents replay and concurrent double-use).
--                 4. BUG: Raw ERROR_MESSAGE() was returned to the caller
--                    (information disclosure). A generic message plus
--                    traceId is returned; full details go to Niv_Error_Log.
--                 5. BUG: NOLOCK removed from security / validation reads
--                    (token, document state) to avoid dirty reads.
--                 6. BUG: Subquery for the society's country could return
--                    more than one row; replaced with TOP (1).
--                 7. Merged the two duplicated master-list queries (IN / ALL)
--                    into one query driven by @master_country_code.
--                 8. All outcomes now go through one response envelope
--                    (success / statusCode / message / data / traceId /
--                    timestamp) with INCLUDE_NULL_VALUES so "data": null is
--                    always present.
--                 9. HTTP codes corrected: missing token 400 -> 401,
--                    society-less token 409 -> 403, expired token 410 -> 401,
--                    re-upload 200 -> 201 (a new version row is created).
--                10. Added TRY...CATCH around the whole procedure, explicit
--                    BEGIN/COMMIT/ROLLBACK TRANSACTION, and error logging
--                    to dbo.Niv_Error_Log (trace_id, procedure_name,
--                    error_number, error_message, error_line, created_on).
--                11. Added empty-document check (0 bytes) and a positive-
--                    value check on @doc_id.
--                12. Single timestamp (@now) used for all date columns;
--                    schema-qualified every object (dbo.); removed unused
--                    variables (@stat, @http_status, @countrycode);
--                    normalized keyword case, naming and 4-space indentation.
--                13. Corrected spelling ("Cahnge log" -> "Change Log",
--                    "indetation" -> "indentation", etc.).
--                14. New rule: an approved document cannot be re-uploaded
--                    (409 "... is already approved."). Implemented inside
--                    the locked latest-version check (6c) rather than as a
--                    separate unordered, non-transactional SELECT that read
--                    an arbitrary version row, compared a BIGINT column to
--                    the VARCHAR @doc_id, and returned 404 instead of 409.
--                    Fixed the "Documenyt" typo.
--                15. Rejected status handled in step 6c. When the latest
--                    active version is rejected ('R'), the upload returns
--                    409 "... was rejected. Please re-upload the document."
--                    alongside the existing pending ('P') and approved ('A')
--                    rules. Only a deactivated ('N') latest version (or no
--                    version at all) now reaches the insert. The versioning
--                    logic (deactivate previous version, @current_version
--                    + 1, 'updated' action and message) is kept active.
--
-- Notes / recommendations (not changed here):
--   * @PassPhrase is hard-coded. Move it to a secured configuration store.
--   * Token lookup decrypts every row of Niv_Society_Tokens (cannot use an
--     index). Consider storing a SHA2_256 hash of the token in an indexed
--     column for lookups.
--   * Add a composite index on dbo.NIV_Society_KYC_Documents
--     (soc_id, document_name_id, version) to keep the HOLDLOCK range narrow.
--   * Step 6a (token consumption) and the country filter in step 5 are
--     currently commented out in this procedure.
-- =============================================
CREATE PROCEDURE [dbo].[USP_Society_KYC_Upload]
    @session_token VARCHAR(MAX),
    @doc_id        VARCHAR(10),
    @doc_url       VARBINARY(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    -----------------------------------------------------------------------
    -- Variables
    -----------------------------------------------------------------------
    -- Response / control
    DECLARE @trace_id            UNIQUEIDENTIFIER = NEWID();
    DECLARE @now                 DATETIME         = GETDATE();
    DECLARE @ProcedureName       NVARCHAR(400)    = QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID))
                                                    + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    DECLARE @StatusCode          INT              = 201;
    DECLARE @Message             VARCHAR(500)     = NULL;
    DECLARE @ErrorMsg            VARCHAR(500)     = NULL;   -- NOT NULL means "stop and respond with error"
    DECLARE @data_json           NVARCHAR(MAX)    = NULL;
    -- Token
    DECLARE @PassPhrase          VARCHAR(100)     = 'KTS';
    DECLARE @token_id            BIGINT           = NULL;
    DECLARE @token_soc_id        VARCHAR(10)      = NULL;
    DECLARE @token_status        VARCHAR(10)      = NULL;
    DECLARE @expires_at          DATETIME         = NULL;
    -- Society / document identifiers
    DECLARE @soc_id_bi           BIGINT           = NULL;
    DECLARE @doc_id_bi           BIGINT           = NULL;
    DECLARE @country_code        VARCHAR(100)     = NULL;
    DECLARE @master_country_code VARCHAR(10)      = NULL;
    DECLARE @document_name       VARCHAR(200)     = NULL;
    -- Versioning
    DECLARE @doc_exists          BIT              = 0;
    DECLARE @latest_status       VARCHAR(20)      = NULL;
    DECLARE @latest_is_active    VARCHAR(20)      = NULL;
    DECLARE @current_version     INT              = 0;
    DECLARE @new_version_int     INT              = 1;
    DECLARE @new_version         VARCHAR(10)      = '1';
    DECLARE @action              VARCHAR(10)      = NULL;
    BEGIN TRY
        -------------------------------------------------------------------
        -- 1. Sanitize inputs
        -------------------------------------------------------------------
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @doc_id        = LTRIM(RTRIM(ISNULL(@doc_id, '')));
        -------------------------------------------------------------------
        -- 2. Basic parameter validation
        -------------------------------------------------------------------
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 401;
            SET @ErrorMsg   = 'Access denied. Session token is required.';
        END
        ELSE IF @doc_id = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorMsg   = 'Provide the document details.';
        END
        ELSE IF @doc_url IS NULL OR DATALENGTH(@doc_url) = 0
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorMsg   = 'Provide the document.';
        END;
        -------------------------------------------------------------------
        -- 3. Validate that doc_id is a positive number and cast to BIGINT
        --    (document_name_id is BIGINT in the target tables)
        -------------------------------------------------------------------
        IF @ErrorMsg IS NULL
        BEGIN
            SET @doc_id_bi = TRY_CAST(@doc_id AS BIGINT);
            IF @doc_id_bi IS NULL OR @doc_id_bi <= 0
            BEGIN
                SET @StatusCode = 400;
                SET @ErrorMsg   = 'Invalid document details.';
            END
        END;
        -------------------------------------------------------------------
        -- 4. Resolve and validate the session token.
        --    The society is taken from the token itself.
        -------------------------------------------------------------------
        IF @ErrorMsg IS NULL
        BEGIN
            SELECT TOP (1)
                @token_id     = id,
                @token_soc_id = society_id,
                @expires_at   = expires_at,
                @token_status = status
            FROM dbo.Niv_Society_Tokens
            WHERE CONVERT(VARCHAR(MAX), DecryptByPassPhrase(@PassPhrase, token)) = @session_token;
            IF @token_id IS NULL
            BEGIN
                SET @StatusCode = 401;
                SET @ErrorMsg   = 'Invalid session token.';
            END
            ELSE IF @token_status <> 'A'
            BEGIN
                SET @StatusCode = 401;
                SET @ErrorMsg   = 'Session token has already been used.';
            END
            ELSE IF @expires_at < @now
            BEGIN
                SET @StatusCode = 401;
                SET @ErrorMsg   = 'Session expired.';
            END
            ELSE IF @token_soc_id IS NULL
            BEGIN
                SET @StatusCode = 403;
                SET @ErrorMsg   = 'Session token is not associated with any society.';
            END
            ELSE
            BEGIN
                SET @soc_id_bi = TRY_CAST(@token_soc_id AS BIGINT);
                IF @soc_id_bi IS NULL
                BEGIN
                    SET @StatusCode = 500;
                    SET @ErrorMsg   = 'Unable to resolve the society associated with this session.';
                END
            END
        END;
        -------------------------------------------------------------------
        -- 5. Validate that the document type exists in the master list.
        --    Indian societies use 'IN' documents; all others use 'ALL'.
        -------------------------------------------------------------------
        IF @ErrorMsg IS NULL
        BEGIN
            SELECT TOP (1)
                @country_code = c.country_short_code
            FROM dbo.Niv_Country_List AS c
            WHERE c.country_name = (SELECT TOP (1) r.country
                                    FROM dbo.Niv_Society_Registrations AS r
                                    WHERE r.soc_id = @token_soc_id);
            SET @master_country_code = CASE WHEN @country_code = 'IN' THEN 'IN' ELSE 'ALL' END;
            SELECT TOP (1)
                @document_name = document_name
            FROM dbo.Niv_KYC_Document_Master
            WHERE document_name_id = @doc_id_bi
              --AND country_code     = @master_country_code
              AND user_type        = 'S'
              AND kyc_for          = 'S'
              AND is_active        = 'A';
            IF @document_name IS NULL
            BEGIN
                SET @StatusCode = 404;
                SET @ErrorMsg   = 'Document type not found.';
            END
        END;
        -------------------------------------------------------------------
        -- 6. Write phase: check state, version, insert.
        --    Everything is committed or rolled back as one unit.
        -------------------------------------------------------------------
        IF @ErrorMsg IS NULL
        BEGIN
            BEGIN TRANSACTION;
            ---- 6a. Consume the session token (guards against replay and
            ----     against two concurrent calls using the same token).
            --UPDATE dbo.Niv_Society_Tokens
            --SET status = 'U'
            --WHERE id         = @token_id
            --  AND status     = 'A'
            --  AND expires_at >= @now;
            --IF @@ROWCOUNT = 0
            --BEGIN
            --    SET @StatusCode = 409;
            --    SET @ErrorMsg   = 'Session token is no longer valid. Please sign in again.';
            --END;
            -- 6b. Locking read of the LATEST version of this document.
            IF @ErrorMsg IS NULL
            BEGIN
                SELECT TOP (1)
                    @doc_exists       = 1,
                    @latest_status    = status,
                    @latest_is_active = is_active,
                    @current_version  = ISNULL(TRY_CAST(version AS INT), 0)
                FROM dbo.NIV_Society_KYC_Documents WITH (UPDLOCK, HOLDLOCK)
                WHERE document_name_id = @doc_id_bi
                  AND soc_id           = @soc_id_bi
                ORDER BY TRY_CAST(version AS INT) DESC;
                -- 6c. Block while the latest active version is pending admin
                --     action ('P'), already approved ('A') or rejected ('R').
                --     Only a deactivated ('N') latest version falls through.
                IF @doc_exists = 1 AND @latest_is_active = 'A' AND @latest_status = 'P'
                BEGIN
                    SET @StatusCode = 409;
                    SET @ErrorMsg   = CONCAT(ISNULL(@document_name, 'This document'),
                                             ' is in pending state. Please wait for admin''s action.');
                END
                ELSE IF @doc_exists = 1 AND @latest_is_active = 'A' AND @latest_status = 'A'
                BEGIN
                    SET @StatusCode = 409;
                    SET @ErrorMsg   = CONCAT(ISNULL(@document_name, 'This document'),
                                             ' is already approved.');
                END
                ELSE IF @doc_exists = 1 AND @latest_is_active = 'A' AND @latest_status = 'R'
                BEGIN
                    SET @StatusCode = 409;
                    SET @ErrorMsg   = CONCAT(ISNULL(@document_name, 'This document'),
                                             ' was rejected. Please re-upload the document.');
                END;
            END;
            -- 6d / 6e. Deactivate previous version(s) and insert the new one.
            IF @ErrorMsg IS NULL
            BEGIN
                IF @doc_exists = 0
                BEGIN
                    SET @new_version_int = 1;
                    SET @action          = 'inserted';
                END
                ELSE
                BEGIN
                    SET @new_version_int = @current_version + 1;
                    SET @action          = 'updated';
                    UPDATE dbo.NIV_Society_KYC_Documents
                    SET is_active  = 'N',
                        updated_on = @now
                    WHERE soc_id           = @soc_id_bi
                      AND document_name_id = @doc_id_bi
                      AND is_active        = 'A';
                END;
                SET @new_version = CONVERT(VARCHAR(10), @new_version_int);
                INSERT INTO dbo.NIV_Society_KYC_Documents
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
                    @now,
                    NULL,
                    NULL,
                    @now,
                    NULL,
                    'N.A.',
                    'A'
                );
                SET @StatusCode = 201;
                SET @Message    = CASE @action
                                      WHEN 'inserted' THEN 'Document uploaded successfully.'
                                      ELSE 'Document re-uploaded and versioned successfully.'
                                  END;
                SET @data_json = (SELECT
                                      @doc_id_bi     AS documentId,
                                      @document_name AS documentName,
                                      @action        AS [action],
                                      @new_version   AS [version]
                                  FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
            END;
            -- Commit on success; roll back when a business rule rejected
            -- the request.
            IF @ErrorMsg IS NULL
                COMMIT TRANSACTION;
            ELSE
                ROLLBACK TRANSACTION;
        END;
    END TRY
    BEGIN CATCH
        -- Capture error details before anything else can overwrite them.
        DECLARE @err_number  INT            = ERROR_NUMBER();
        DECLARE @err_message NVARCHAR(4000) = ERROR_MESSAGE();
        DECLARE @err_line    INT            = ERROR_LINE();
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        -- Log after the rollback so the log row is not undone.
        -- A failure while logging must never hide the original error.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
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
                @trace_id,
                @ProcedureName,
                @err_number,
                LEFT(@err_message, 8000),
                @err_line,
                GETDATE()
            );
        END TRY
        BEGIN CATCH
            -- Intentionally ignored: logging is best-effort.
        END CATCH;
        SET @StatusCode = 500;
        SET @ErrorMsg   = 'An unexpected error occurred. Please contact support and quote the trace id.';
        SET @data_json  = NULL;
    END CATCH;
    -----------------------------------------------------------------------
    -- 7. Single response envelope (success and error)
    -----------------------------------------------------------------------
    SELECT
        CAST(CASE WHEN @ErrorMsg IS NULL THEN 1 ELSE 0 END AS BIT)  AS [success],
        @StatusCode                                                 AS [statusCode],
        COALESCE(@ErrorMsg, @Message)                               AS [message],
        JSON_QUERY(@data_json)                                      AS [data],
        CONVERT(VARCHAR(36), @trace_id)                             AS [traceId],
        CONVERT(VARCHAR(30), SYSUTCDATETIME(), 126) + 'Z'           AS [timestamp]
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES;
END
GO
