/****** Object:  StoredProcedure [dbo].[USP_Admin_Staff_KYC_Approve_Reject]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 01-NOV-2026
-- Modified:    01-Nov-2026
-- Modified:
-- Description: Approves or rejects a pending KYC document of a guard (vendor / staff)
--              on behalf of a logged-in admin user.
--
--              Flow
--              ----
--              1. Sanitise and validate the input parameters                  -> 400
--              2. Validate the admin session token                            -> 401
--              3. Authorise the role (any one of the required permissions)    -> 403
--              4. Resolve the reviewer (active admin user + active profile)   -> 403
--              5. Inside ONE atomic transaction:
--                   a. Lock and read the KYC document                         -> 404 / 409
--                   b. APPROVE : document -> 'A', vendor contract -> 'A',
--                                staff record -> 'A', registration token closed
--                   c. REJECT  : document -> 'R' (+ reason), registration token
--                                re-opened at the KYC re-upload step
--                   d. Write a row to Niv_Admin_Audit_Logs (success only)
--              6. Any unexpected error: rollback, write a row to Niv_Error_Log and
--                 return a generic 500 with a support reference id               -> 500
--
-- Parameters:
--   @session_token     Admin session token (required)
--   @kycdocid          NIV_Vendor_KYC_Documents.KYC_doc_id to review (required)
--   @vendorid          Vendor (guard) that must own the document (required)
--   @documentresponse  'A' = approve, 'R' = reject (required, case-insensitive)
--   @rejectreason      Mandatory when @documentresponse = 'R'
--   @ipadd             Caller IP address, max 45 characters (required)
--   @dinfo             Caller device / user agent information (required)
--
-- Returns:     ONE row, ONE column [response] holding a JSON envelope:
--
--              {
--                "success"    : true | false,
--                "statusCode" : 200 | 400 | 401 | 403 | 404 | 409 | 500,
--                "message"    : "Human readable message",
--                "data"       : { ... } | null,
--                "error"      : { "code": "...", "referenceId": "..." } | null,
--                "timestamp"  : "2026-11-01T10:30:00.000"
--              }
--
--              HTTP status codes used
--              ----------------------
--              200 OK                    Document approved / rejected
--              400 Bad Request           Missing or invalid input
--              401 Unauthorized          Missing / invalid / expired session
--              403 Forbidden             Role lacks permission, or reviewer inactive
--              404 Not Found             KYC document not found / not owned by guard
--              409 Conflict              Document already approved / rejected / not pending
--              500 Internal Server Error Unexpected failure (details only in Niv_Error_Log;
--                                        caller receives error.referenceId = trace_id)
--
--              "data" node on 200 (approve):
--                { "documentStatus":"A", "reviewedOn":"...", "guardProfileActivated":true,
--                  "registrationStep":"REG_COMP" }
--              "data" node on 200 (reject):
--                { "documentStatus":"R", "reviewedOn":"...", "guardProfileActivated":false,
--                  "registrationStep":"KYCRU", "rejectReason":"<reason given by reviewer>" }
--
-- Change log:
--   Version  Date         Author          Description
--   -------  -----------  --------------  --------------------------------------------------
--   1.0      01-NOV-2026   Venkata Ramana  Initial version.
--   2.0      01-Nov-2026  Venkata Ramana  Refactor:
--                                         - Wrapped in TRY...CATCH with XACT_ABORT, explicit
--                                           BEGIN / COMMIT / ROLLBACK TRANSACTION.
--                                         - Response is now a single JSON envelope
--                                           (success, statusCode, message, data, error,
--                                           timestamp) instead of an unused variable.
--                                         - Standard HTTP codes (200/400/401/403/404/409/500).
--                                         - Success writes to Niv_Admin_Audit_Logs; CATCH
--                                           writes to Niv_Error_Log (trace_id returned to the
--                                           caller as error.referenceId).
--                                         - Reject reason is returned in the response.
--                                         - Spelling corrected (Authorisation -> Authorization,
--                                           Sanitise -> Sanitize in code comments, etc.).
--                                         - Bug fixes (see list below).
--
--   BUGS FIXED IN 2.0
--   -----------------
--   B1  Leftover SSMS template line "SELECT <@Param1, sysname, @p1>, ..." made the
--       procedure fail to compile / return garbage. Removed.
--   B2  The procedure never returned anything to the caller (@DataJson / @ResponseJson
--       were built but never selected). A JSON response is now always returned.
--   B3  Invalid @documentresponse (anything other than A / R) returned 200 and did
--       nothing. Now validated up-front and returns 400.
--   B4  Missing KYC document passed every check and reported success. Now returns 404.
--   B5  Reviewer lookup was done in two separate statements and could write a NULL
--       approver_name. Now a single join, and an inactive / unknown reviewer returns 403.
--   B6  Transaction was left open on a validation failure (conflict). Every path now
--       ends in COMMIT or ROLLBACK; CATCH rolls back using XACT_STATE().
--   B7  Parameters were trimmed but never length-checked. @ipadd is now validated
--       against the Niv_Admin_Audit_Logs.ip_address limit (45) so the audit insert can
--       never be truncated / fail.
--   B8  Success data previously exposed internal ids (commented out); they stay out.
--
--   NOTES / RECOMMENDATIONS (BCNF normalization)
--   --------------------------------------------
--   N1  NIV_Vendor_KYC_Documents.approver_name depends on approved_by (a non-key
--       attribute), i.e. approved_by -> approver_name. This is a transitive dependency
--       and violates 3NF / BCNF. It is still written here for backward compatibility
--       with existing screens and reports. RECOMMENDATION: drop the column and obtain
--       the name by joining approved_by -> Niv_Admin_Users -> Niv_Users.
--   N2  NIV_Vendor_KYC_Documents.is_active is fully determined by status
--       (status -> is_active). Redundant column; RECOMMENDATION: keep one of them.
--   N3  Niv_Vendor.contract_status and Niv_Staff_Details.status both mirror the
--       guard's activation state. RECOMMENDATION: keep a single source of truth.
--   N4  NIV_Staff_Registration_Token.ip_address / user_agent duplicate what is now
--       held in Niv_Admin_Audit_Logs. RECOMMENDATION: rely on the audit table.
--   N5  The permission list is held in a table variable (set-based join) rather than a
--       hard-coded IN list, so it can later be moved to a reference table without
--       changing the logic.
--   N6  Reject path: the registration token is re-opened only if it is currently
--       active (isactive = 'A'), exactly as in the original code. If a token can be
--       deactivated before KYC review, the re-upload step would not be re-opened;
--       please confirm this business rule.
--   N7  Permission ids 3, 23, 43, 63 are "Register Guard" screen permissions carried
--       over from the original code. Please confirm that view-level permissions are the
--       intended gate for an approve / reject action.
--   N8  @PassPhrase is hard-coded as in the original code. Move to secure storage.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Admin_Staff_KYC_Approve_Reject]
    @session_token      VARCHAR(MAX),
    @kycdocid           BIGINT,
    @vendorid           BIGINT,
    @documentresponse   VARCHAR(10),
    @rejectreason       VARCHAR(MAX) = '',
    @ipadd              VARCHAR(100),
    @dinfo              VARCHAR(100)
AS
BEGIN
    -- NOCOUNT: stop "n rows affected" messages from interfering with the result set.
    -- XACT_ABORT: any run-time error dooms the transaction so CATCH can roll it back.
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    ----------------------------------------------------------------------
    -- Response variables
    ----------------------------------------------------------------------
    DECLARE @StatusCode     INT              = 200;                -- HTTP status code of the response
    DECLARE @Message        NVARCHAR(500)    = N'Success';         -- Message shown to the caller
    DECLARE @ReferenceId    UNIQUEIDENTIFIER = NULL;               -- Support reference (500 only) = Niv_Error_Log.trace_id
    DECLARE @DataJson       NVARCHAR(MAX)    = NULL;               -- "data" node of the response
    DECLARE @ErrorJson      NVARCHAR(MAX)    = NULL;               -- "error" node of the response
    DECLARE @ResponseJson   NVARCHAR(MAX)    = NULL;               -- Final response envelope
    ----------------------------------------------------------------------
    -- Session validation variables
    ----------------------------------------------------------------------
    DECLARE @PassPhrase     VARCHAR(100)     = 'KTS';              -- TODO: move to secure storage (never hard-code secrets)
    DECLARE @CurrentDate    DATETIME         = GETDATE();          -- Computed once: GETDATE() is not allowed inside
                                                                   -- fn_ValidateAdminSession, and it keeps every
                                                                   -- timestamp written by this call identical
    DECLARE @AdminId        BIGINT           = NULL;               -- Admin user that owns the session
    DECLARE @RoleId         BIGINT           = NULL;               -- Role of the session owner (used for authorization)
    DECLARE @FnErrorCode    INT              = NULL;               -- Status returned by the session function
    DECLARE @FnErrorMsg     VARCHAR(500)     = NULL;               -- Message returned by the session function
    DECLARE @RowCount       INT              = 0;                  -- Row count captured after DML / function calls
    ----------------------------------------------------------------------
    -- Reviewer (approver) details
    ----------------------------------------------------------------------
    DECLARE @ApproverName   VARCHAR(200)     = NULL;               -- Display name stored on the KYC document
    ----------------------------------------------------------------------
    -- KYC document details (as currently stored in the database)
    ----------------------------------------------------------------------
    DECLARE @RetrievedVendorId  BIGINT       = NULL;               -- Vendor that owns the KYC document
    DECLARE @DocStatus          VARCHAR(20)  = NULL;               -- Current document status: P (pending) / A / R
    ----------------------------------------------------------------------
    -- Audit trail variables (written to Niv_Admin_Audit_Logs on success)
    ----------------------------------------------------------------------
    DECLARE @AuditAction    VARCHAR(50)      = NULL;               -- KYC_APPROVED / KYC_REJECTED
    DECLARE @OldValueJson   NVARCHAR(MAX)    = NULL;               -- State of the document before the change
    DECLARE @NewValueJson   NVARCHAR(MAX)    = NULL;               -- State of the document after the change
    ----------------------------------------------------------------------
    -- Error details (captured in CATCH, for logging only - never returned to the caller)
    ----------------------------------------------------------------------
    DECLARE @ErrNumber      INT              = NULL;
    DECLARE @ErrMessage     NVARCHAR(4000)   = NULL;
    DECLARE @ErrLine        INT              = NULL;
    DECLARE @ErrProcedure   NVARCHAR(256)    = NULL;
    ----------------------------------------------------------------------
    -- Permissions that allow this operation (ANY of these is sufficient).
    -- NOTE: these ids are the "Register Guard" screen permissions carried over
    --       from the original code. Confirm that "view" permissions are really
    --       the intended gate for an approve / reject action.
    ----------------------------------------------------------------------
    DECLARE @RequiredPermission TABLE
    (
        permission_id BIGINT NOT NULL PRIMARY KEY
    );
    INSERT INTO @RequiredPermission (permission_id)
    VALUES (3), (23), (43), (63);
    BEGIN TRY
        ------------------------------------------------------------------
        -- Step 1: Sanitize the input parameters
        ------------------------------------------------------------------
        SET @session_token    = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @documentresponse = UPPER(LTRIM(RTRIM(ISNULL(@documentresponse, ''))));
        SET @rejectreason     = LTRIM(RTRIM(ISNULL(@rejectreason, '')));
        SET @ipadd            = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo            = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        SET @kycdocid         = ISNULL(@kycdocid, 0);
        SET @vendorid         = ISNULL(@vendorid, 0);
        ------------------------------------------------------------------
        -- Step 2: Validate the input parameters (-> 400 Bad Request)
        ------------------------------------------------------------------
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Session token is required.';
        END
        ELSE IF @kycdocid = 0
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'KYC document details are required.';
        END
        ELSE IF @vendorid = 0
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Guard (vendor) details are required.';
        END
        ELSE IF @documentresponse = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Document response is required.';
        END
        ELSE IF @documentresponse NOT IN ('A', 'R')
        BEGIN
            -- BUG FIX (B3): previously any other value returned 200 with no action taken
            SET @StatusCode = 400;
            SET @Message    = N'Document response must be ''A'' (approve) or ''R'' (reject).';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'IP address is required.';
        END
        ELSE IF LEN(@ipadd) > 45
        BEGIN
            -- BUG FIX (B7): Niv_Admin_Audit_Logs.ip_address is VARCHAR(45)
            SET @StatusCode = 400;
            SET @Message    = N'IP address is invalid.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Device information is required.';
        END
        ELSE IF @documentresponse = 'R' AND @rejectreason = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'Reject reason is required for a rejected document.';
        END
        ------------------------------------------------------------------
        -- Step 3: Session validation (authentication -> 401 / pass-through)
        ------------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @AdminId     = v.AdminUserId,
                   @RoleId      = v.RoleId,
                   @FnErrorCode = v.ErrorCode,
                   @FnErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDate) AS v;
            SET @RowCount = @@ROWCOUNT;     -- Capture immediately; the next statement would reset it
            IF @RowCount = 0 OR @FnErrorCode IS NULL
            BEGIN
                -- Function returned nothing: treat as an invalid session
                SET @StatusCode = 401;
                SET @Message    = N'Invalid or expired session.';
            END
            ELSE IF @FnErrorCode <> 200
            BEGIN
                -- Pass through the function's verdict (e.g. 401 expired)
                SET @StatusCode = @FnErrorCode;
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
            END
        END
        ------------------------------------------------------------------
        -- Step 4: Authorization (role must hold at least one permission -> 403)
        ------------------------------------------------------------------
        IF @StatusCode = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Role_Permissions AS rp      -- No NOLOCK: authorization needs committed data
                                  INNER JOIN @RequiredPermission AS rq
                                          ON rq.permission_id = rp.permission_id
                           WHERE  rp.role_id = @RoleId)
        BEGIN
            SET @StatusCode = 403;
            SET @Message    = N'You are not allowed to perform this operation.';
        END
        ------------------------------------------------------------------
        -- Step 5: Resolve the reviewer (active admin user + active user profile)
        -- BUG FIX (B5): one join, executed once for both approve and reject.
        -- Previously the lookup was repeated per branch, unused on reject, and a
        -- NULL approver name could be written silently on approve.
        ------------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SELECT @ApproverName = u.user_id
            FROM   dbo.Niv_Admin_Users AS au
                   INNER JOIN dbo.Niv_Users AS u
                           ON u.id = au.user_id
            WHERE  au.admin_user_id = @AdminId
              AND  au.is_active     = 'A'
              AND  u.isactive       = 'A';
            IF @ApproverName IS NULL
            BEGIN
                SET @StatusCode = 403;
                SET @Message    = N'Reviewer account is inactive or not found.';
            END
        END
        ------------------------------------------------------------------
        -- Step 6: Process the document inside a single atomic transaction
        ------------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            BEGIN TRANSACTION;
            -- Read the document WITH locks (no NOLOCK) so a second reviewer cannot
            -- approve / reject the same document while this call is in progress.
            SELECT @DocStatus         = d.status,
                   @RetrievedVendorId = d.vendorid
            FROM   dbo.NIV_Vendor_KYC_Documents AS d WITH (UPDLOCK, HOLDLOCK)
            WHERE  d.KYC_doc_id = @kycdocid;
            SET @RowCount = @@ROWCOUNT;
            IF @RowCount = 0
            BEGIN
                -- BUG FIX (B4): previously a missing document passed all checks and returned success
                SET @StatusCode = 404;
                SET @Message    = N'KYC document not found.';
            END
            ELSE IF @RetrievedVendorId <> @vendorid
            BEGIN
                SET @StatusCode = 404;
                SET @Message    = N'Selected KYC document does not belong to the selected guard.';
            END
            ELSE IF @DocStatus = 'A'
            BEGIN
                SET @StatusCode = 409;      -- Conflict: already processed
                SET @Message    = N'Selected document is already approved.';
            END
            ELSE IF @DocStatus = 'R'
            BEGIN
                SET @StatusCode = 409;
                SET @Message    = N'Selected document is already rejected.';
            END
            ELSE IF ISNULL(@DocStatus, '') <> 'P'
            BEGIN
                -- Only Pending documents can be reviewed
                SET @StatusCode = 409;
                SET @Message    = N'Selected document is not in a pending state.';
            END
            ----------------------------------------------------------
            -- 6a: APPROVE
            ----------------------------------------------------------
            IF @StatusCode = 200 AND @documentresponse = 'A'
            BEGIN
                -- Approve the KYC document (status = 'P' guard protects against concurrent updates)
                UPDATE dbo.NIV_Vendor_KYC_Documents WITH (ROWLOCK)
                SET    is_active     = 'A',
                       status        = 'A',
                       approved_on   = @CurrentDate,
                       approved_by   = @AdminId,
                       approver_name = @ApproverName,       -- See note N1 (BCNF)
                       updated_on    = @CurrentDate,
                       reviewed_on   = @CurrentDate
                WHERE  KYC_doc_id = @kycdocid
                  AND  status     = 'P';
                SET @RowCount = @@ROWCOUNT;
                IF @RowCount = 0
                BEGIN
                    -- Someone else changed the document between the read and the update
                    SET @StatusCode = 409;
                    SET @Message    = N'Document was already processed by another reviewer.';
                END
                ELSE
                BEGIN
                    -- Activate the vendor contract (only if still pending)
                    UPDATE dbo.Niv_Vendor WITH (ROWLOCK)
                    SET    contract_status = 'A'
                    WHERE  vendor_id       = @RetrievedVendorId
                      AND  contract_status = 'P';
                    -- Activate the guard's staff record (only if still pending)
                    UPDATE dbo.Niv_Staff_Details WITH (ROWLOCK)
                    SET    status = 'A'
                    WHERE  vendor_id = @RetrievedVendorId
                      AND  status    = 'P';
                    -- Close the registration journey: completed, token deactivated
                    UPDATE dbo.NIV_Staff_Registration_Token WITH (ROWLOCK)
                    SET    is_registration_completed = 'Y',
                           isactive                  = 'N',
                           current_step              = 'REG_COMP',
                           ip_address                = @ipadd,
                           user_agent                = @dinfo
                    WHERE  vid      = @RetrievedVendorId
                      AND  isactive = 'A';
                    SET @Message     = N'KYC approved. Guard profile is activated.';
                    SET @AuditAction = 'KYC_APPROVED';
                    SET @NewValueJson =
                    (
                        SELECT 'A'          AS status,
                               @AdminId     AS approvedBy,
                               @CurrentDate AS approvedOn
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                    );
                END
            END
            ----------------------------------------------------------
            -- 6b: REJECT
            ----------------------------------------------------------
            ELSE IF @StatusCode = 200 AND @documentresponse = 'R'
            BEGIN
                -- Reject the KYC document and store the reason
                UPDATE dbo.NIV_Vendor_KYC_Documents WITH (ROWLOCK)
                SET    is_active     = 'P',
                       status        = 'R',
                       reject_reason = @rejectreason,
                       updated_on    = @CurrentDate,
                       reviewed_on   = @CurrentDate
                WHERE  KYC_doc_id = @kycdocid
                  AND  status     = 'P';
                SET @RowCount = @@ROWCOUNT;
                IF @RowCount = 0
                BEGIN
                    SET @StatusCode = 409;
                    SET @Message    = N'Document was already processed by another reviewer.';
                END
                ELSE
                BEGIN
                    -- Re-open the registration journey at the KYC re-upload step (see note N6)
                    UPDATE dbo.NIV_Staff_Registration_Token WITH (ROWLOCK)
                    SET    is_registration_completed = 'N',
                           isactive                  = 'A',
                           current_step              = 'KYCRU',
                           ip_address                = @ipadd,
                           user_agent                = @dinfo
                    WHERE  vid      = @RetrievedVendorId
                      AND  isactive = 'A';
                    SET @Message     = N'KYC rejected. Please re-upload the KYC document.';
                    SET @AuditAction = 'KYC_REJECTED';
                    SET @NewValueJson =
                    (
                        SELECT 'R'            AS status,
                               @rejectreason  AS rejectReason,
                               @AdminId       AS reviewedBy,
                               @CurrentDate   AS reviewedOn
                        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                    );
                END
            END
            ----------------------------------------------------------
            -- 6c: Audit trail (success only, inside the same transaction
            --     so the change and its audit row commit or roll back together)
            ----------------------------------------------------------
            IF @StatusCode = 200
            BEGIN
                SET @OldValueJson =
                (
                    SELECT @DocStatus AS status
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                );
                INSERT INTO dbo.Niv_Admin_Audit_Logs
                (
                    admin_user_id,
                    society_id,         -- Not applicable to a guard KYC review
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
                    @AdminId,
                    NULL,
                    @AuditAction,
                    'Guard Registration',
                    'KYC_DOCUMENT',
                    @kycdocid,
                    @OldValueJson,
                    @NewValueJson,
                    @ipadd,
                    @dinfo,
                    @CurrentDate
                );
                COMMIT TRANSACTION;
                -- Build the "data" node of the response.
                -- rejectReason is included only for a rejected document (NULL keys are omitted).
                SET @DataJson =
                (
                    SELECT @documentresponse                                 AS documentStatus,
                           CONVERT(VARCHAR(23), @CurrentDate, 126)           AS reviewedOn,
                           CAST(CASE WHEN @documentresponse = 'A'
                                     THEN 1 ELSE 0 END AS BIT)               AS guardProfileActivated,
                           CASE WHEN @documentresponse = 'A'
                                THEN 'REG_COMP' ELSE 'KYCRU' END             AS registrationStep,
                           CASE WHEN @documentresponse = 'R'
                                THEN @rejectreason END                       AS rejectReason
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                );
            END
            ELSE
            BEGIN
                -- Not found / conflict: nothing was changed, release the locks
                ROLLBACK TRANSACTION;
            END
        END
    END TRY
    BEGIN CATCH
        -- Undo everything (XACT_ABORT may already have doomed the transaction)
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @ErrNumber    = ERROR_NUMBER();
        SET @ErrMessage   = ERROR_MESSAGE();
        SET @ErrLine      = ERROR_LINE();
        SET @ErrProcedure = ISNULL(ERROR_PROCEDURE(), OBJECT_NAME(@@PROCID));
        -- Generic message for the caller; internals are never exposed
        SET @StatusCode  = 500;
        SET @Message     = N'An unexpected error occurred. Please contact support with the reference id.';
        SET @ReferenceId = NEWID();
        SET @DataJson    = NULL;
        -- Log the error. A failure while logging must never mask the original response.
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
                @ReferenceId,
                @ErrProcedure,
                @ErrNumber,
                @ErrMessage,
                @ErrLine,
                GETDATE()
            );
        END TRY
        BEGIN CATCH
            -- Intentionally empty: the caller still receives the 500 envelope below
            SET @ErrNumber = ERROR_NUMBER();
        END CATCH
    END CATCH
    ----------------------------------------------------------------------
    -- Step 7: Build and return the JSON response envelope (single exit point)
    ----------------------------------------------------------------------
    IF @StatusCode <> 200
    BEGIN
        SET @ErrorJson =
        (
            SELECT CASE @StatusCode
                        WHEN 400 THEN 'BAD_REQUEST'
                        WHEN 401 THEN 'UNAUTHORIZED'
                        WHEN 403 THEN 'FORBIDDEN'
                        WHEN 404 THEN 'NOT_FOUND'
                        WHEN 409 THEN 'CONFLICT'
                        WHEN 500 THEN 'INTERNAL_SERVER_ERROR'
                        ELSE 'ERROR'
                   END                  AS code,
                   @ReferenceId         AS referenceId      -- Only populated for 500 (NULL keys are omitted)
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );
    END
    SET @ResponseJson =
    (
        SELECT CAST(CASE WHEN @StatusCode = 200 THEN 1 ELSE 0 END AS BIT) AS success,
               @StatusCode                                                 AS statusCode,
               @Message                                                    AS message,
               JSON_QUERY(@DataJson)                                       AS data,
               JSON_QUERY(@ErrorJson)                                      AS error,
               CONVERT(VARCHAR(23), @CurrentDate, 126)                     AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS response;
END
GO
