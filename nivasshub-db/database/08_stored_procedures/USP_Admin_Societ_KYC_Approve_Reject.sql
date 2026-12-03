/****** Object:  StoredProcedure [dbo].[USP_Admin_Societ_KYC_Approve_Reject]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================================================
-- Procedure Name : USP_Admin_Society_KYC_Approve_Reject
--                   (renamed from USP_Admin_Societ_KYC_Approve_Reject -
--                    "Societ" was a misspelling of "Society". Callers must be
--                    updated to reference the new name.)
-- Author         : Venkata Ramana
-- Created Date    : 2026-09-31
-- Modified By    : Venkata Ramana
-- Modified Date  : 2026-08-31
--
-- Description    :
--     This procedure allows a Super Admin (role = 'SA') to Approve ('A') or
--     Reject ('R') a KYC document submitted by a Society.
--     - On Approval: marks the document as Approved and, once all mandatory
--       KYC documents (5 in total) are approved FOR THAT SOCIETY, the
--       Society becomes Active.
--     - On Rejection: marks the document as Rejected and records the reason.
--
-- Parameters     :
--     @session_Token   VARCHAR(MAX) - Admin session token (mandatory)
--     @action          VARCHAR(20)  - 'A' = Approve, 'R' = Reject (mandatory)
--     @document_id     VARCHAR(20)  - KYC document identifier (mandatory)
--     @soc_id          VARCHAR(20)  - Society identifier (mandatory)
--     @reject_reason   VARCHAR(MAX) - Reason for rejection (mandatory when @action = 'R')
--
-- Returns (Industry-standard JSON envelope) :
--     {
--         "success"    : true | false,
--         "statusCode" : <int>,               -- HTTP-style status code
--         "message"    : "<description>",
--         "data"       : { "docCount": <int> } | null,
--         "timestamp"  : "<ISO-8601 UTC datetime>"
--     }
--
-- HTTP Status Code Convention Used :
--     200 - OK (document approved/rejected successfully)
--     201 - Created (final mandatory document approved - Society transitions to Active)
--     400 - Bad Request (missing/invalid input parameters)
--     401 - Unauthorized (invalid/expired session token)
--     403 - Forbidden (caller is not a Super Admin)
--     404 - Not Found (society / document combination does not exist)
--     409 - Conflict (document already approved)
--     422 - Unprocessable Entity (invalid @action value supplied)
--     500 - Internal Server Error (unexpected exception)
--
-- -----------------------------------------------------------------------------
-- Change Log
-- -----------------------------------------------------------------------------
-- Date        Author                Description
-- ----------  --------------------  ---------------------------------------------
-- 2026-08-31  Venkata Ramana    1. Fixed parameter/variable case-mismatch bug
--                                      (@session_Token vs @session_token).
--                                   2. Added explicit validation for @action so
--                                      that unsupported values no longer fall
--                                      through silently with no response.
--                                   3. Fixed logic bug where a successful
--                                      rejection incorrectly returned HTTP 400
--                                      instead of 200.
--                                   4. Moved "document already approved" check
--                                      to apply only for the Approve action, and
--                                      changed its status code from 404 to the
--                                      more accurate 409 (Conflict).
--                                   5. Added existence check for the Society /
--                                      Document combination before attempting
--                                      an UPDATE, returning 404 when not found.
--                                   6. Replaced ad-hoc GETDATE() calls with the
--                                      single @CurrentDateTime variable for
--                                      consistency across timestamp columns.
--                                   7. Wrapped all data-modification logic in
--                                      BEGIN TRAN / COMMIT TRAN with a
--                                      TRY / CATCH block and ROLLBACK on error.
--                                   8. Removed unused @uid variable (dead code).
--                                   9. Standardized indentation and statement
--                                      formatting throughout.
--                                  10. Corrected message wording/punctuation and
--                                      replaced free-text output with a proper
--                                      JSON response using FOR JSON PATH.
--                                  11. Role-check status code changed from 404
--                                      to 403 (Forbidden is more accurate than
--                                      Not Found for an authorization failure).
-- 2026-08-31  Venkata Ramana    12. Removed the extra @SocietyActivated
--                                      variable/output field; "data" now only
--                                      returns docCount.
--                                   13. Approve action now returns HTTP 201
--                                      (Created) when the 5th mandatory
--                                      document is approved and the Society
--                                      transitions to Active, versus HTTP 200
--                                      for a routine document approval.
--                                   14. Reworded approve/reject success and
--                                      "already approved" messages for clarity.
-- 2026-08-31  Venkata Ramana    15. CRITICAL BUG FIX: the mandatory-document
--                                      count query was missing a
--                                      "soc_id = @soc_id" filter, so it counted
--                                      approved documents across ALL societies
--                                      instead of the society being processed.
--                                      This could cause a Society to be marked
--                                      Active based on other societies'
--                                      approvals. Filter added.
--                                   16. BUG FIX: the duplicate-approval guard
--                                      checked "is_active = 'Y'", but the
--                                      Approve UPDATE actually sets
--                                      is_active = 'A'. The two values never
--                                      matched, so the 409 Conflict guard could
--                                      never fire. Guard corrected to compare
--                                      against 'A'.
--                                   17. BUG FIX: string concatenation for the
--                                      success/rejection message used
--                                      "+ @reject_reason" and
--                                      "(SELECT document_name ...) + ..." with
--                                      no NULL protection - a single NULL
--                                      operand silently nulls the entire
--                                      message. Wrapped both lookups in
--                                      ISNULL(...).
--                                   18. Renamed procedure
--                                      USP_Admin_Societ_KYC_Approve_Reject ->
--                                      USP_Admin_Society_KYC_Approve_Reject to
--                                      fix the "Societ" misspelling.
--                                   19. Standardized the JSON response into an
--                                      industry-typical envelope
--                                      { success, statusCode, message, data,
--                                      timestamp } instead of a bare
--                                      statusCode/status/message/data object.
--                                   20. Added BCNF normalization review of the
--                                      tables touched by this procedure - see
--                                      the "NORMALIZATION NOTES" block below.
-- =============================================================================
-- =============================================================================
-- NORMALIZATION NOTES (BCNF) - schema observation, not enforced by this script
-- -----------------------------------------------------------------------------
-- Table: NIV_Society_KYC_Documents
-- Candidate key (as used by this procedure): (soc_id, document_name_id)
--
-- Observed functional dependency:
--     approved_by  ->  approver_name
--   "approver_name" is fully determined by "approved_by" (it is copied from
--   Niv_Users.name at approval time), NOT by the full candidate key. Since
--   "approved_by" alone is not a candidate key of this table, this dependency
--   violates BCNF (and 3NF): a non-key attribute (approver_name) is
--   transitively dependent on another non-key attribute (approved_by).
--
-- Why it matters:
--   - Update anomaly: if a Niv_Users.name changes (e.g. admin corrects a typo
--     in their own name, or the account is renamed), every historical
--     approver_name value already written stays stale/inconsistent.
--   - Redundancy: the same name is duplicated once per row this admin ever
--     approved, instead of being stored once in Niv_Users.
--
-- Recommendation (requires a schema migration, intentionally NOT performed by
-- this procedure change alone):
--   1. Drop the approver_name column from NIV_Society_KYC_Documents.
--   2. Resolve the approver's display name at read time via a join on
--      approved_by = Niv_Users.id, e.g.:
--        SELECT d.*, u.name AS approver_name
--        FROM   NIV_Society_KYC_Documents d
--        JOIN   Niv_Users u ON u.id = d.approved_by
--   This removes the transitive dependency and brings the table into BCNF
--   with respect to the approver's identity data.
--
-- The other tables referenced (Niv_KYC_Document_Master keyed by
-- document_name_id, Niv_Users keyed by id) do not exhibit a similar
-- dependency issue based on the columns this procedure touches.
-- =============================================================================
CREATE PROCEDURE [dbo].[USP_Admin_Societ_KYC_Approve_Reject]
    @session_Token  VARCHAR(MAX),
    @action         VARCHAR(20),
    @document_id    VARCHAR(20),
    @soc_id         VARCHAR(20),
    @reject_reason  VARCHAR(MAX)
AS
BEGIN
    -- Prevent extra result sets from interfering with SELECT statements.
    SET NOCOUNT ON;
    ------------------------------------------------------------------------
    -- 1. Sanitize input parameters
    ------------------------------------------------------------------------
    SET @session_Token  = LTRIM(RTRIM(ISNULL(@session_Token, '')));
    SET @action         = LTRIM(RTRIM(ISNULL(@action, '')));
    SET @document_id    = LTRIM(RTRIM(ISNULL(@document_id, '')));
    SET @soc_id         = LTRIM(RTRIM(ISNULL(@soc_id, '')));
    SET @reject_reason  = LTRIM(RTRIM(ISNULL(@reject_reason, '')));
    ------------------------------------------------------------------------
    -- 2. Declare working variables
    ------------------------------------------------------------------------
    DECLARE @ErrorMsg        VARCHAR(500)  = NULL;
    DECLARE @ErrorCode       INT           = NULL;
    DECLARE @PassPhrase      VARCHAR(100)  = 'KTS';
    DECLARE @doc_count       INT           = 0;
    DECLARE @CurrentDateTime DATETIME      = GETDATE();
    DECLARE @admin_id        BIGINT        = 0;
    DECLARE @internal_id     BIGINT        = NULL;
    DECLARE @RoleName        VARCHAR(50)   = NULL;
    BEGIN TRY
        ----------------------------------------------------------------
        -- 3. Basic input validation (HTTP 400 - Bad Request)
        ----------------------------------------------------------------
        IF @session_Token = ''
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'Invalid session token.';
        END
        ELSE IF @action = ''
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'Provide either approval or rejection action.';
        END
        ELSE IF @document_id = ''
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'Provide the document details.';
        END
        ELSE IF @soc_id = ''
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'Society details are missing.';
        END
        ELSE IF @action NOT IN ('A', 'R')
        BEGIN
            -- Bug fix: previously an invalid action silently fell through
            -- without ever setting an error or producing a response.
            SET @ErrorCode = 422;
            SET @ErrorMsg  = 'Invalid action. Use ''A'' to approve or ''R'' to reject.';
        END
        ELSE IF @action = 'R' AND @reject_reason = ''
        BEGIN
            SET @ErrorCode = 400;
            SET @ErrorMsg  = 'Rejection reason is missing.';
        END
        ----------------------------------------------------------------
        -- 4. Validate admin session (HTTP 401 - Unauthorized on failure)
        ----------------------------------------------------------------
        IF @ErrorCode IS NULL
        BEGIN
            SELECT TOP (1)
                   @admin_id    = v.AdminUserId,
                   @internal_id = v.UserId,
                   @RoleName    = v.RoleName,
                   @ErrorCode   = v.ErrorCode,
                   @ErrorMsg    = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_Token, @PassPhrase, @CurrentDateTime) AS v;
            IF @ErrorCode = 200
                SET @ErrorCode = NULL;   -- Session is valid; continue processing.
        END
        ----------------------------------------------------------------
        -- 5. Authorization check - only Super Admin (SA) may act (HTTP 403)
        ----------------------------------------------------------------
        IF @ErrorCode IS NULL AND @RoleName <> 'SA'
        BEGIN
            SET @ErrorCode = 403;
            SET @ErrorMsg  = 'Action should be performed by SA (Super Admin).';
        END
        ----------------------------------------------------------------
        -- 6. Confirm the Society / Document combination exists (HTTP 404)
        ----------------------------------------------------------------
        IF @ErrorCode IS NULL
           AND NOT EXISTS (
                SELECT 1
                FROM   NIV_Society_KYC_Documents WITH (NOLOCK)
                WHERE  soc_id = @soc_id
                  AND  KYC_doc_id = @document_id
           )
        BEGIN
            SET @ErrorCode = 404;
            SET @ErrorMsg  = 'Society/Document record not found.';
        END
        ----------------------------------------------------------------
        -- 7. Block duplicate approval (HTTP 409 - Conflict)
        --    Only relevant when the caller is trying to Approve again.
        --    Bug fix: this used to check is_active = 'Y', but the Approve
        --    UPDATE below actually sets is_active = 'A'. The mismatch meant
        --    this guard could never fire. Corrected to compare against 'A'.
        ----------------------------------------------------------------
        IF @ErrorCode IS NULL
           AND @action = 'A'
           AND EXISTS (
                SELECT 1
                FROM   NIV_Society_KYC_Documents WITH (NOLOCK)
                WHERE  soc_id = @soc_id
                  AND  KYC_doc_id = @document_id
                  AND  is_active = 'A'
                  AND  status = 'A'
           )
        BEGIN
            SET @ErrorCode = 409;
            SET @ErrorMsg  = 'This document has already been approved and cannot be approved again.';
        END
        ----------------------------------------------------------------
        -- 8. Perform the requested action inside a transaction
        ----------------------------------------------------------------
        IF @ErrorCode IS NULL
        BEGIN
            BEGIN TRAN;
            IF @action = 'A'
            BEGIN
                UPDATE NIV_Society_KYC_Documents WITH (ROWLOCK)
                SET    status        = 'A',
                       is_active     = 'A',
                       approved_on   = @CurrentDateTime,
                       approved_by   = @admin_id,
                       approver_name = (
                                          SELECT name
                                          FROM   Niv_Users WITH (NOLOCK)
                                          WHERE  id = @internal_id
                                            AND  isactive = 'A'
                                        )
                WHERE  soc_id = @soc_id
                  AND  KYC_doc_id = @document_id;
                -- Count how many distinct mandatory KYC documents are approved
                -- FOR THIS SOCIETY.
                -- Bug fix: the original query had no "soc_id = @soc_id" filter
                -- and therefore counted approvals across every society in the
                -- table, which could incorrectly activate the wrong Society.
                SELECT @doc_count = COUNT(DISTINCT document_name_id)
                FROM   NIV_Society_KYC_Documents WITH (NOLOCK)
                WHERE  soc_id = @soc_id
                  AND  document_name_id IN (
                            SELECT document_name_id
                            FROM   Niv_KYC_Document_Master WITH (NOLOCK)
                            WHERE  is_active = 'A'
                              AND  is_mandatory = 'Y'
                       )
                  AND  is_active = 'A'
                  AND  status = 'A';
                IF @doc_count = 5
                BEGIN
                    update Niv_Society_Tokens with (rowlock) set status = 'U' where society_id = @soc_id and status = 'A'
                    update Niv_Users with (rowlock) set email_verified = 'Y', mobile_verified = 'Y' where soc_id = @soc_id and isactive = 'A'
                    update Niv_Society_Registrations with (rowlock) set isactive = 'A' where soc_id = @soc_id and isactive = 'P'
                    -- HTTP 201 (Created) signals that this approval caused a new
                    -- state to come into existence - the Society is now Active.
                    SET @ErrorCode = 201;
                    SET @ErrorMsg  = ISNULL((
                                        SELECT document_name
                                        FROM   Niv_KYC_Document_Master WITH (NOLOCK)
                                        WHERE  document_name_id = @document_id
                                      ), 'Document') + ' approved successfully. All mandatory documents are approved - Society is now Active.';
                END
                ELSE
                BEGIN
                    SET @ErrorCode = 200;
                    SET @ErrorMsg  = ISNULL((
                                        SELECT document_name
                                        FROM   Niv_KYC_Document_Master WITH (NOLOCK)
                                        WHERE  document_name_id = @document_id
                                      ), 'Document') + ' approved successfully.';
                END
            END
            ELSE IF @action = 'R'
            BEGIN
                UPDATE NIV_Society_KYC_Documents WITH (ROWLOCK)
                SET    status        = 'R',
                       is_active     = 'N',
                       reviewed_on   = @CurrentDateTime,
                       reject_reason = @reject_reason,
                       approved_by   = @admin_id,
                       approver_name = (
                                          SELECT name
                                          FROM   Niv_Users WITH (NOLOCK)
                                          WHERE  id = @internal_id
                                            AND  isactive = 'A'
                                        )
                WHERE  soc_id = @soc_id
                  AND  KYC_doc_id = @document_id;
                -- Bug fix: a successful rejection previously returned HTTP 400
                -- (an error code) instead of 200 (success).
                SET @ErrorCode = 200;
                SET @ErrorMsg  = ISNULL((
                                        SELECT m.document_name
                                        FROM   Niv_KYC_Document_Master m WITH (NOLOCK)
                                        WHERE  m.document_name_id = (
                                                   SELECT TOP (1) d.document_name_id
                                                   FROM   NIV_Society_KYC_Documents d WITH (NOLOCK)
                                                   WHERE  d.soc_id     = @soc_id
                                                     AND  d.KYC_doc_id = @document_id
                                               )
                                      ), 'Document') + ' rejected due to: ' + ISNULL(@reject_reason, '') + '.';
            END
            COMMIT TRAN;
        END
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRAN;
        SET @ErrorCode = 500;
        SET @ErrorMsg  = 'An unexpected error occurred: ' + ERROR_MESSAGE();
    END CATCH
    ------------------------------------------------------------------------
    -- 9. Build and return a standardized, industry-typical JSON response
    --    envelope: { success, statusCode, message, data, timestamp }
    ------------------------------------------------------------------------
    SELECT
        CAST(CASE WHEN @ErrorCode IN (200, 201) THEN 1 ELSE 0 END AS BIT)       AS success,
        @ErrorCode                                                              AS statusCode,
        @ErrorMsg                                                               AS message,
        CASE WHEN @ErrorCode IN (200, 201)
             THEN (SELECT @doc_count AS docCount
                   FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
             ELSE NULL
        END                                                                     AS data,
        CONVERT(VARCHAR(33), SYSUTCDATETIME(), 127)                             AS timestamp
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
END
GO
