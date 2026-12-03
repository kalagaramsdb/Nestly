/****** Object:  StoredProcedure [dbo].[USP_Guard_KYC_Documents_Approve_Reject]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-10-24
-- Modified:    2026-10-24 - Refactor: transaction handling, JSON response, HTTP status codes, bug fixes
-- Modified:    
-- Description: Approves or rejects a single KYC document submitted by a guard (vendor).
--              The procedure:
--                1. Validates and normalises all input parameters.
--                2. Authenticates the admin session (dbo.fn_ValidateAdminSession).
--                3. Authorises the caller (role must hold at least one required permission).
--                4. Locks and validates the KYC document (exists, belongs to the guard, still Pending).
--                5. In ONE transaction:
--                     Approve ('A') -> document approved, vendor contract activated,
--                                      staff record activated, registration token closed.
--                     Reject  ('R') -> document rejected with reason, registration token
--                                      re-opened at the KYC re-upload step.
--                6. Returns a single JSON envelope (see Returns).
--
-- Parameters:  @session_token     Admin session token (required)
--              @kycdocid          Primary key of the KYC document (required)
--              @vendorid          Guard / vendor the document must belong to (required)
--              @documentresponse  'A' = Approve, 'R' = Reject (required)
--              @rejectreason      Mandatory when @documentresponse = 'R'
--              @ipadd             Client IP address (required, stored on the registration token)
--              @dinfo             Client device / user-agent (required, stored on the registration token)
--
-- Returns:     One row, one column (ResponseJson) containing:
--              {
--                "success"     : true | false,
--                "statusCode"  : 200 | 400 | 401 | 403 | 404 | 409 | 500,
--                "message"     : "Human readable message",
--                "data"        : { "kycDocId", "vendorId", "documentStatus",
--                                  "reviewedOn", "guardProfileActivated" } | null,
--                "referenceId" : GUID (only populated for 500 errors, for support lookup),
--                "timestamp"   : UTC time in ISO 8601 format
--              }
--
-- HTTP status codes used:
--              200 OK            - Document approved / rejected
--              400 Bad Request   - Missing or invalid input
--              401 Unauthorized  - Session missing, invalid or expired
--              403 Forbidden     - Caller lacks permission / reviewer account inactive
--              404 Not Found     - KYC document not found for the selected guard
--              409 Conflict      - Document already processed (approved / rejected)
--              500 Server Error  - Unexpected failure (details logged, never returned)
--
-- Change log:
--   2026-10-24  Refactor and bug-fix release
--     - [BUG]  Procedure never returned a result; success message was stored in @ErrMessage
--              and discarded. Now returns a JSON envelope.
--     - [BUG]  Document not found (NULL lookup) silently passed validation and returned success.
--              Now returns 404.
--     - [BUG]  @documentresponse was not validated; any value other than A/R returned 200 with
--              no action taken. Now restricted to 'A' or 'R' (case-insensitive) and normalised.
--     - [BUG]  Multiple dependent updates ran without a transaction, so a failure part-way left
--              data inconsistent. Now wrapped in BEGIN/COMMIT TRAN with TRY/CATCH + XACT_ABORT.
--     - [BUG]  Document status was read with NOLOCK (dirty read) and then acted upon; two
--              reviewers could process the same document. Now read with UPDLOCK/HOLDLOCK inside
--              the transaction and the update is re-checked via @@ROWCOUNT.
--     - [BUG]  Approver name resolved by a sub-query that returned NULL when the admin/user was
--              inactive, silently writing a NULL approver. Now resolved once up-front; inactive
--              reviewer is rejected with 403.
--     - [BUG]  Reject branch looked up @uid but never used it. Lookup is now done once for both.
--     - [BUG]  Already approved / rejected documents returned 403; now 409 Conflict. Other
--              non-pending states are also blocked (only 'P' can be processed).
--     - [BUG]  Authorisation error 'documnet' / 'declained' / 'detils' etc. typos corrected.
--     - Replaced scattered GETDATE() calls with a single @CurrentDate for consistent timestamps.
--     - Renamed variables to PascalCase and removed cryptic names (@retrivevendorid, @uid ...).
--     - Added schema prefix (dbo.) and table aliases throughout.
--     - Replaced generic 'Process declained.' with specific messages for IP and device info.
--   2026-10-24  Initial version - Venkata Ramana
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Guard_KYC_Documents_Approve_Reject]
    @session_token      VARCHAR(MAX),
    @kycdocid           BIGINT,
    @vendorid           BIGINT,
    @documentresponse   VARCHAR(10),
    @rejectreason       VARCHAR(MAX) = '',
    @ipadd              VARCHAR(100),
    @dinfo              VARCHAR(100)
AS
BEGIN
    -- Suppress "rows affected" messages so they do not interfere with the JSON result set
    SET NOCOUNT ON;
    -- Any run-time error automatically dooms the transaction; CATCH then rolls it back
    SET XACT_ABORT ON;
    ----------------------------------------------------------------------
    -- Response variables
    ----------------------------------------------------------------------
    DECLARE @StatusCode     INT              = 200;                -- HTTP status code of the response
    DECLARE @Message        NVARCHAR(500)    = N'Success';         -- Response message shown to the caller
    DECLARE @ReferenceId    UNIQUEIDENTIFIER = NULL;               -- Support reference (only for 500 errors)
    DECLARE @DataJson       NVARCHAR(MAX)    = NULL;               -- "data" node of the response
    DECLARE @ResponseJson   NVARCHAR(MAX)    = NULL;               -- Final response envelope
    ----------------------------------------------------------------------
    -- Session validation variables
    ----------------------------------------------------------------------
    DECLARE @PassPhrase     VARCHAR(100)     = 'KTS';              -- TODO: move to secure storage (never hard-code secrets)
    DECLARE @CurrentDate    DATETIME         = GETDATE();          -- Computed once; GETDATE() is not allowed inside
                                                                   -- fn_ValidateAdminSession, and it keeps every
                                                                   -- timestamp written by this call identical
    DECLARE @AdminId        BIGINT           = NULL;               -- Admin user that owns the session
    DECLARE @RoleId         BIGINT           = NULL;               -- Role of the session owner (used for authorisation)
    DECLARE @FnErrorCode    INT              = NULL;               -- Status returned by the session function
    DECLARE @FnErrorMsg     VARCHAR(500)     = NULL;               -- Message returned by the session function
    DECLARE @RowCount       INT              = 0;                  -- Row count captured after DML / function calls
    ----------------------------------------------------------------------
    -- Reviewer (approver) details
    ----------------------------------------------------------------------
    DECLARE @UserId         BIGINT           = NULL;               -- Niv_Users.id linked to the admin user
    DECLARE @ApproverName   VARCHAR(200)     = NULL;               -- Display name stored on the KYC document
    ----------------------------------------------------------------------
    -- KYC document details (as currently stored in the database)
    ----------------------------------------------------------------------
    DECLARE @RetrievedVendorId  BIGINT       = NULL;               -- Vendor that owns the KYC document
    DECLARE @DocStatus          VARCHAR(20)  = NULL;               -- Current document status: P / A / R
    ----------------------------------------------------------------------
    -- Error details (captured in CATCH, for logging only - never returned to the caller)
    ----------------------------------------------------------------------
    DECLARE @ErrNumber      INT              = NULL;
    DECLARE @ErrMessage     NVARCHAR(4000)   = NULL;
    DECLARE @ErrLine        INT              = NULL;
    DECLARE @ErrProcedure   NVARCHAR(256)    = NULL;
    ----------------------------------------------------------------------
    -- Permissions that allow this operation (ANY of these is sufficient).
    -- NOTE: these IDs are the "Register Guard" screen permissions carried over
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
        -- Step 1: Normalise input (trim, replace NULLs with safe defaults)
        ------------------------------------------------------------------
        SET @session_token    = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @documentresponse = UPPER(LTRIM(RTRIM(ISNULL(@documentresponse, ''))));
        SET @rejectreason     = LTRIM(RTRIM(ISNULL(@rejectreason, '')));
        SET @ipadd            = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo            = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        SET @kycdocid         = ISNULL(@kycdocid, 0);
        SET @vendorid         = ISNULL(@vendorid, 0);
        ------------------------------------------------------------------
        -- Step 2: Input validation (first failure wins -> 400 Bad Request)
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
            -- BUG FIX: previously any other value returned 200 with no action taken
            SET @StatusCode = 400;
            SET @Message    = N'Document response must be ''A'' (approve) or ''R'' (reject).';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = N'IP address is required.';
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
        -- Step 4: Authorisation (role must hold at least one permission -> 403)
        ------------------------------------------------------------------
        IF @StatusCode = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Role_Permissions AS rp      -- No NOLOCK: authorisation needs committed data
                                  INNER JOIN @RequiredPermission AS rq
                                          ON rq.permission_id = rp.permission_id
                           WHERE  rp.role_id = @RoleId)
        BEGIN
            SET @StatusCode = 403;
            SET @Message    = N'You are not allowed to perform this operation.';
        END
        if @StatusCode = 200 and exists (select 1 from NIV_Guard_Otp_Verifications with (nolock) where vendor_id = @vendorid and is_used = 0)
        BEGIN
            SET @StatusCode = 403;
            SET @Message    = N'Venor mobile verification is not completed.';
        END
        ------------------------------------------------------------------
        -- Step 5: Resolve the reviewer (active admin user + active user profile)
        -- BUG FIX: done once, up-front, for both approve and reject. Previously the
        -- lookup was repeated per branch, unused on reject, and a NULL approver
        -- name could be written silently on approve.
        ------------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SELECT @UserId = au.user_id
            FROM   dbo.Niv_Admin_Users AS au
            WHERE  au.admin_user_id = @AdminId
              AND  au.is_active     = 'A';
            SELECT @ApproverName = u.user_id
            FROM   dbo.Niv_Users AS u
            WHERE  u.id       = @UserId
              AND  u.isactive = 'A';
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
                -- BUG FIX: previously a missing document passed all checks and returned success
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
            -- 6a. APPROVE
            ----------------------------------------------------------
            IF @StatusCode = 200 AND @documentresponse = 'A'
            BEGIN
                -- Approve the KYC document (status = 'P' guard protects against concurrent updates)
                UPDATE dbo.NIV_Vendor_KYC_Documents WITH (ROWLOCK)
                SET    is_active     = 'A',
                       status        = 'A',
                       approved_on   = @CurrentDate,
                       approved_by   = @AdminId,
                       approver_name = @ApproverName,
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
                    UPDATE dbo.NIV_Guard_Registration_Token WITH (ROWLOCK)
                    SET    is_registration_completed = 'Y',
                           isactive                  = 'N',
                           current_step              = 'REG_COMP',
                           ip_address                = @ipadd,
                           user_agent                = @dinfo
                    WHERE  vid      = @RetrievedVendorId
                      AND  isactive = 'A';
                    SET @Message = N'KYC approved. Guard profile is activated.';
                END
            END
            ----------------------------------------------------------
            -- 6b. REJECT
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
                    -- Re-open the registration journey at the KYC re-upload step
                    UPDATE dbo.NIV_Guard_Registration_Token WITH (ROWLOCK)
                    SET    is_registration_completed = 'N',
                           isactive                  = 'A',
                           current_step              = 'KYCRU',
                           ip_address                = @ipadd,
                           user_agent                = @dinfo
                    WHERE  vid      = @RetrievedVendorId
                      AND  isactive = 'A';
                    SET @Message = N'KYC rejected. Please re-upload the KYC document.';
                END
            END
            ----------------------------------------------------------
            -- Commit only on success; any business failure rolls back
            ----------------------------------------------------------
            IF @StatusCode = 200
            BEGIN
                COMMIT TRANSACTION;
                -- Build the "data" node of the response
                SET @DataJson =
                (
                    SELECT --@kycdocid                                         AS kycDocId,
                           --@RetrievedVendorId                                AS vendorId,
                           @documentresponse                                 AS documentStatus,
                           CONVERT(VARCHAR(19), @CurrentDate, 126)           AS reviewedOn,
                           CAST(CASE WHEN @documentresponse = 'A'
                                     THEN 1 ELSE 0 END AS BIT)               AS guardProfileActivated
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                );
            END
            ELSE
            BEGIN
                ROLLBACK TRANSACTION;
            END
        END
    END TRY
    BEGIN CATCH
        -- Roll back anything still open (XACT_STATE() covers doomed transactions as well)
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        -- Capture error details for logging only
        SET @ErrNumber    = ERROR_NUMBER();
        SET @ErrMessage   = ERROR_MESSAGE();
        SET @ErrLine      = ERROR_LINE();
        SET @ErrProcedure = ERROR_PROCEDURE();
        -- Generate a reference the caller can quote to support
        SET @ReferenceId = NEWID();
        SET @DataJson    = NULL;
        -- TODO: persist @ReferenceId, @ErrNumber, @ErrMessage, @ErrLine, @ErrProcedure to
        --       your central error-log table (name not known from the supplied code), e.g.:
        --   INSERT INTO dbo.Niv_Error_Log (reference_id, error_number, error_message, error_line, error_procedure, logged_on)
        --   VALUES (@ReferenceId, @ErrNumber, @ErrMessage, @ErrLine, @ErrProcedure, GETDATE());
        -- Keep this INSERT outside the rolled-back transaction (it is, because we rolled back above).
        -- Never leak internal details to the caller
        SET @StatusCode = 500;
        SET @Message    = N'An unexpected error occurred. Please contact support with the reference ID.';
    END CATCH
    ----------------------------------------------------------------------
    -- Step 7: Build and return the JSON response envelope
    ----------------------------------------------------------------------
    SET @ResponseJson =
    (
        SELECT CAST(CASE WHEN @StatusCode BETWEEN 200 AND 299
                         THEN 1 ELSE 0 END AS BIT)                  AS [success],
               @StatusCode                                          AS [statusCode],
               @Message                                             AS [message],
               JSON_QUERY(@DataJson)                                AS [data],         -- null when there is no payload
               @ReferenceId                                         AS [referenceId],  -- only set for 500 errors
               CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127)          AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS ResponseJson;
END
GO
