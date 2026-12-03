/****** Object:  StoredProcedure [dbo].[USP_User_KYC_Approve_Reject]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:          Himasaiteja Tummala
-- Create date:     2026-09-23
-- Modified By:     Venkata Ramana
-- Modified date:   2026-10-09
-- Description:     Approves or rejects a user's KYC document.
--                   Validates the caller's session token, confirms the
--                   caller holds the Super Admin (SA) role, then marks
--                   the given KYC document as Approved ('A') or
--                   Rejected ('R'). A rejection reason is mandatory when
--                   rejecting, and is cleared when approving.
--
--                   On approval, if this document completes the full set
--                   of mandatory KYC documents for the user (per country
--                   and user-type rules), the user account is activated
--                   and a temporary password is generated. In that case
--                   the response also carries the user's temp password,
--                   mobile number and email so the caller can notify the
--                   user (see "Data" node below).
--
-- Parameters:
--   @session_token   Session token of the admin performing the action
--   @action          'A' = Approve, 'R' = Reject
--   @reject_Reason   Mandatory when @action = 'R'; ignored/cleared when @action = 'A'
--   @doc_id          Primary key of NIV_User_KYC_Documents to act on
--   @document_name   Display name of the document, used in the response message
--
-- Returns:
--   A single JSON object:
--     {
--       "StatusCode": <int>,
--       "Status":     "<standard HTTP reason phrase>",
--       "Message":    "<human readable message>",
--       "Data":       { "TempPassword": "...", "MobileNumber": "...", "Email": "..." } | null
--     }
--   "Data" is populated ONLY when this approval completed the user's
--   mandatory KYC set and the user was activated; otherwise it is null.
--
--   StatusCode follows standard HTTP semantics:
--     200  OK                     - action completed successfully
--     201  Created                - approval completed the user's mandatory
--                                    KYC set; the user was activated and a
--                                    temp password/credentials were
--                                    generated (see "Data" node)
--     400  Bad Request            - missing / invalid input
--     401  Unauthorized           - session token invalid or expired
--     403  Forbidden              - caller is not a Super Admin
--     404  Not Found              - @doc_id does not exist
--     500  Internal Server Error  - unexpected error (see CATCH block)
--
-- Change log:
-- ----------  ---------------  --------------------------------------------
-- Date        Author           Change
-- ----------  ---------------  --------------------------------------------
-- 2026-09-23  Venkata Ramana   * Wrapped logic in TRY/CATCH with an explicit
--                                transaction (BEGIN TRAN / COMMIT / ROLLBACK)
--                              * BUG FIX: approver_name sub-query had a
--                                hard-coded "A.user_id = 2" instead of the
--                                signed-in admin -> now uses @AdminId,
--                                matched against the correct column
--                                (A.admin_user_id, not A.user_id, which is
--                                the FK to Niv_Users.id used in the join)
--                              * BUG FIX: original code did
--                                ISNULL(@doc_id,'') on a BIGINT parameter,
--                                which mixes bigint/varchar and throws a
--                                conversion error before validation runs.
--                                Replaced with a direct NULL/<=0 check.
--                              * BUG FIX: no validation that @action was one
--                                of the two accepted values; anything other
--                                than 'A'/'R' silently fell through with no
--                                response at all. Added an explicit
--                                whitelist check (400 otherwise).
--                              * BUG FIX: no @@ROWCOUNT check after UPDATE,
--                                so an unmatched @doc_id still returned
--                                "Approved/Rejected Successfully" (200)
--                                instead of 404.
--                              * @reject_Reason is now forced to NULL when
--                                @action = 'A' - a reject reason is not
--                                applicable to an approval and is no longer
--                                persisted in that case.
--                              * Response is returned as JSON via
--                                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER.
-- 2026-09-23  Venkata Ramana   Second pass - fixed additional bugs found
--                              while implementing the temp-credential
--                              response requirement:
--                              * CRITICAL BUG FIX: doc owner lookup used a
--                                hard-coded "KYC_doc_id = 5" instead of
--                                "KYC_doc_id = @doc_id".
--                              * CRITICAL BUG FIX: the mandatory-document
--                                completeness check used
--                                "document_name_id IN (@DocumentIds)" on a
--                                comma-separated string and had no user_id
--                                filter. Replaced with STRING_SPLIT + an
--                                explicit COUNT comparison scoped to
--                                @DocUserId.
--                              * BUG FIX: owner/country/mandatory-doc
--                                lookups now run only after the UPDATE is
--                                confirmed to have matched a row.
--                              * BUG FIX: standardized on @PassPhrase for
--                                DECRYPTBYPASSPHRASE.
--                              * Locals renamed/normalized (@DocUserId,
--                                @UserType, @CountryCode,
--                                @MandatoryDocCount, @ActiveDocCount).
--                              * Status field returns standard HTTP reason
--                                phrases.
--                              * Added a "Data" node (TempPassword,
--                                MobileNumber, Email) when the approval
--                                completed the mandatory KYC set. Built
--                                with JSON_QUERY(). NOTE: plaintext
--                                PII/credentials - transmit securely, do
--                                not log, force reset on first login.
--                              * Fixed activation message grammar.
--                              * Temp password spaces in name replaced with
--                                underscores ("Ravi_Kumar_9876543210").
--                              * Auto-activation branch returns 201 Created.
--                              * NOTE (not changed): table/column casing
--                                still mixes styles; parameter names left
--                                as-is to avoid breaking named-parameter
--                                callers.
-- 2026-10-09  Venkata Ramana   Third pass - temp password not returned even
--                              when all mandatory documents were approved:
--                              * CRITICAL BUG FIX: the completeness check
--                                counted rows with is_active = 'A', but the
--                                approval UPDATE sets status = 'A' and never
--                                touches is_active. The count therefore did
--                                not reflect the approval, activation never
--                                fired and Data stayed null. Now counts
--                                status = 'A'.
--                              * BUG FIX: country detection compared
--                                mobile_Country_Code to the exact string
--                                '+91'. Now normalized (trim, strip '+' and
--                                spaces) so '+91', '91', ' +91 ' all match
--                                India. A blank/NULL code is treated as
--                                non-India (ALL), as before.
--                              * BUG FIX: STRING_SPLIT value is trimmed
--                                before CAST to BIGINT.
--                              * HARDENING: if activation ran but the temp
--                                password could not be built (NULL name /
--                                mobile or wrong passphrase), the procedure
--                                now THROWs, rolling back the whole
--                                transaction and returning 500, instead of
--                                activating the user with a broken password
--                                hash and returning 201 with Data = null.
-- =============================================
CREATE PROCEDURE [dbo].[USP_User_KYC_Approve_Reject]
    @session_token   VARCHAR(MAX),
    @action          VARCHAR(10),
    @reject_Reason   VARCHAR(MAX) = '',
    @doc_id          BIGINT,
    @document_name   VARCHAR(200)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @ErrorMsg          VARCHAR(500)  = NULL;      -- Response message
    DECLARE @ErrorCode         INT           = NULL;      -- HTTP-style status code
    DECLARE @PassPhrase        VARCHAR(100)  = 'KTS';     -- Token / data decryption passphrase (single source of truth)
    DECLARE @AdminId           BIGINT        = NULL;      -- Resolved admin_user_id from session
    DECLARE @UserId            BIGINT        = NULL;      -- Resolved user_id (admin) from session
    DECLARE @RoleName          VARCHAR(50)   = NULL;      -- Resolved role name from session
    DECLARE @CurrentDateTime   DATETIME      = GETDATE(); -- Used to check token expiry / stamp rows
    DECLARE @RowsAffected      INT           = 0;         -- Rows touched by the KYC document UPDATE
    DECLARE @DocUserId         BIGINT        = NULL;      -- Owner (user_id) of the KYC document being actioned
    DECLARE @UserType          VARCHAR(10)   = NULL;      -- User type of the document owner
    DECLARE @CountryCode       VARCHAR(10)   = NULL;      -- Document owner's mobile country code
    DECLARE @DocumentIds       VARCHAR(MAX)  = NULL;      -- Comma-separated list of mandatory document_name_ids
    DECLARE @MandatoryDocCount INT           = 0;         -- Count of mandatory documents required
    DECLARE @ActiveDocCount    INT           = 0;         -- Count of that user's mandatory documents currently approved
    DECLARE @TempPassword      VARCHAR(MAX)  = NULL;      -- Populated only when the user is auto-activated
    DECLARE @MobileNumber      VARCHAR(MAX)  = NULL;      -- Populated only when the user is auto-activated
    DECLARE @Email             VARCHAR(MAX)  = NULL;      -- Populated only when the user is auto-activated
    -- ------------------------------------------------------------
    -- Step 0: Normalize / trim inputs
    -- ------------------------------------------------------------
    SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
    SET @action         = UPPER(LTRIM(RTRIM(ISNULL(@action, ''))));
    SET @reject_Reason  = LTRIM(RTRIM(ISNULL(@reject_Reason, '')));
    SET @document_name  = LTRIM(RTRIM(ISNULL(@document_name, '')));
    -- @doc_id is BIGINT and is validated directly (NULL / <= 0) in Step 1.
    BEGIN TRY
        -- ------------------------------------------------------------
        -- Step 1: Basic input validation
        -- ------------------------------------------------------------
        IF @session_token = ''
        BEGIN
            SET @ErrorCode = 400; -- Bad Request
            SET @ErrorMsg  = 'Session token is required.';
        END
        ELSE IF @action = ''
        BEGIN
            SET @ErrorCode = 400; -- Bad Request
            SET @ErrorMsg  = 'Action for the document is required.';
        END
        ELSE IF @action NOT IN ('A', 'R')
        BEGIN
            SET @ErrorCode = 400; -- Bad Request
            SET @ErrorMsg  = 'Action must be either ''A'' (Approve) or ''R'' (Reject).';
        END
        ELSE IF @doc_id IS NULL OR @doc_id <= 0
        BEGIN
            SET @ErrorCode = 400; -- Bad Request
            SET @ErrorMsg  = 'Provide the document details.';
        END
        ELSE IF @action = 'R' AND @reject_Reason = ''
        BEGIN
            SET @ErrorCode = 400; -- Bad Request
            SET @ErrorMsg  = 'Provide the rejection reason.';
        END
        -- A rejection reason is not applicable when approving.
        IF @ErrorCode IS NULL AND @action = 'A'
        BEGIN
            SET @reject_Reason = NULL;
        END
        -- ------------------------------------------------------------
        -- Step 2: Validate session token and resolve admin/user info
        -- ------------------------------------------------------------
        IF @ErrorCode IS NULL
        BEGIN
            SELECT TOP (1)
                @AdminId   = v.AdminUserId,
                @UserId    = v.UserId,
                @RoleName  = v.RoleName,
                @ErrorCode = v.ErrorCode,
                @ErrorMsg  = v.ErrorMsg
            FROM dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDateTime) AS v;
            IF @@ROWCOUNT = 0 OR @AdminId IS NULL
            BEGIN
                SET @ErrorCode = 401; -- Unauthorized
                SET @ErrorMsg  = 'Invalid or expired session token.';
            END
        END
        -- ------------------------------------------------------------
        -- Step 3: Authorization check - only a Super Admin (SA) may
        --         perform this action
        -- ------------------------------------------------------------
        IF @ErrorCode = 200 AND @RoleName <> 'SA'
        BEGIN
            SET @ErrorCode = 403; -- Forbidden
            SET @ErrorMsg  = 'Action should be performed by SA (Super Admin).';
        END
        -- ------------------------------------------------------------
        -- Step 4: Approve / Reject the document
        -- ------------------------------------------------------------
        IF @ErrorCode = 200
        BEGIN
            BEGIN TRAN;
            IF @action = 'A'
            BEGIN
                UPDATE NIV_User_KYC_Documents WITH (ROWLOCK)
                SET    status        = 'A',
                       updated_on    = @CurrentDateTime,
                       reviewed_on   = @CurrentDateTime,
                       approved_by   = @AdminId,
                       reject_reason = NULL,
                       approver_name = (
                           SELECT u.name
                           FROM   Niv_Admin_Users A WITH (NOLOCK)
                                  INNER JOIN Niv_Users u WITH (NOLOCK) ON A.user_id = u.id
                           WHERE  A.admin_user_id = @AdminId
                                  AND A.is_active   = 'A'
                                  AND u.isactive    = 'A'
                       )
                WHERE  KYC_doc_id = @doc_id;
                SET @RowsAffected = @@ROWCOUNT;
                IF @RowsAffected = 0
                BEGIN
                    SET @ErrorCode = 404; -- Not Found
                    SET @ErrorMsg  = 'Document not found.';
                END
                ELSE
                BEGIN
                    -- ------------------------------------------------------------
                    -- Resolve the document owner and their KYC profile.
                    -- ------------------------------------------------------------
                    SELECT @DocUserId = user_id,
                           @UserType  = user_type
                    FROM   NIV_User_KYC_Documents WITH (NOLOCK)
                    WHERE  KYC_doc_id = @doc_id;
                    SELECT @CountryCode = mobile_Country_Code
                    FROM   Niv_Users WITH (NOLOCK)
                    WHERE  id = @DocUserId;
                    -- Normalize country code: '+91', '91', ' +91 ' all mean India.
                    IF REPLACE(REPLACE(LTRIM(RTRIM(ISNULL(@CountryCode, ''))), '+', ''), ' ', '') = '91'
                    BEGIN
                        SELECT @DocumentIds = STRING_AGG(CAST(document_name_id AS VARCHAR(MAX)), ',')
                        FROM   Niv_KYC_Document_Master WITH (NOLOCK)
                        WHERE  user_type     = 'U'
                               AND kyc_for      = @UserType
                               AND country_code = 'IN'
                               AND is_mandatory = 'Y';
                    END
                    ELSE
                    BEGIN
                        SELECT @DocumentIds = STRING_AGG(CAST(document_name_id AS VARCHAR(MAX)), ',')
                        FROM   Niv_KYC_Document_Master WITH (NOLOCK)
                        WHERE  user_type     = 'U'
                               AND kyc_for      = @UserType
                               AND country_code = 'ALL'
                               AND is_mandatory = 'Y';
                    END
                    -- ------------------------------------------------------------
                    -- Has this user now got ALL of their mandatory documents
                    -- approved?
                    -- FIX: the approval UPDATE sets status = 'A' and does not
                    -- touch is_active, so the count must use status = 'A'.
                    -- The UPDATE above is in the same transaction, so the
                    -- document just approved is included in the count.
                    -- If is_active marks soft-deleted / replaced uploads, add:
                    --     AND is_active = 'A'
                    -- ------------------------------------------------------------
                    SELECT @MandatoryDocCount = COUNT(*)
                    FROM   STRING_SPLIT(ISNULL(@DocumentIds, ''), ',')
                    WHERE  LTRIM(RTRIM(value)) <> '';
                    SELECT @ActiveDocCount = COUNT(DISTINCT document_name_id)
                    FROM   NIV_User_KYC_Documents WITH (NOLOCK)
                    WHERE  user_id = @DocUserId
                           AND status = 'A'
                           AND document_name_id IN (
                                   SELECT CAST(LTRIM(RTRIM(value)) AS BIGINT)
                                   FROM   STRING_SPLIT(ISNULL(@DocumentIds, ''), ',')
                                   WHERE  LTRIM(RTRIM(value)) <> ''
                               );
                    IF @MandatoryDocCount > 0 AND @ActiveDocCount >= @MandatoryDocCount
                    BEGIN
                        UPDATE dbo.Niv_Users WITH (ROWLOCK)
                        SET    isactive      = 'A',
                               Password_hash = ENCRYPTBYPASSPHRASE(
                                   @PassPhrase,
                                   (SELECT REPLACE(LTRIM(RTRIM(name)), ' ', '_') + '_' + CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, mobile_number))
                                    FROM   Niv_Users WITH (NOLOCK)
                                    WHERE  id = @DocUserId)
                               )
                        WHERE  id     = @DocUserId
                               AND soc_id = (SELECT soc_id FROM Niv_Users WITH (NOLOCK) WHERE id = @DocUserId);
                        UPDATE dbo.Niv_Residents WITH (ROWLOCK)
                        SET    is_active = 'A'
                        WHERE  user_id = @DocUserId
                               AND soc_id  = (SELECT soc_id FROM Niv_Users WITH (NOLOCK) WHERE id = @DocUserId);
                        UPDATE dbo.Niv_User_Roles WITH (ROWLOCK)
                        SET    isactive = 'A'
                        WHERE  user_id    = @DocUserId
                               AND society_id = (SELECT soc_id FROM Niv_Users WITH (NOLOCK) WHERE id = @DocUserId);
                        -- ------------------------------------------------------------
                        -- Fetch the (decrypted) temp password, mobile number and
                        -- email so they can be returned to the caller.
                        -- SECURITY NOTE: plaintext PII / credentials - transmit over
                        -- a secure channel, do not log, force change on first login.
                        -- ------------------------------------------------------------
                        SELECT @TempPassword = REPLACE(LTRIM(RTRIM(name)), ' ', '_') + '_' + CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, mobile_number)),
                               @MobileNumber = CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, mobile_number)),
                               @Email        = CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, email))
                        FROM   Niv_Users WITH (NOLOCK)
                        WHERE  id = @DocUserId;
                        -- HARDENING: never activate a user with a broken password.
                        -- THROW jumps to CATCH, which rolls back the whole
                        -- transaction (including the document approval) and
                        -- returns 500 with this message.
                        IF @TempPassword IS NULL
                        BEGIN
                            THROW 50001, 'Unable to generate temp password (user name or mobile number is missing, or could not be decrypted). Approval rolled back.', 1;
                        END
                        SET @ErrorCode = 201; -- Created (user account activated + temp credentials generated)
                        SET @ErrorMsg  = 'Mandatory KYC completed. User activated successfully.';
                    END
                    ELSE
                    BEGIN
                        SET @ErrorCode = 200; -- OK
                        SET @ErrorMsg  = @document_name + ' approved successfully.';
                    END
                END
            END
            ELSE IF @action = 'R'
            BEGIN
                UPDATE NIV_User_KYC_Documents WITH (ROWLOCK)
                SET    status        = 'R',
                       reject_reason = @reject_Reason,
                       updated_on    = @CurrentDateTime,
                       reviewed_on   = @CurrentDateTime,
                       approved_by   = @AdminId,
                       approver_name = (
                           SELECT u.name
                           FROM   Niv_Admin_Users A WITH (NOLOCK)
                                  INNER JOIN Niv_Users u WITH (NOLOCK) ON A.user_id = u.id
                           WHERE  A.admin_user_id = @AdminId
                                  AND A.is_active   = 'A'
                                  AND u.isactive    = 'A'
                       )
                WHERE  KYC_doc_id = @doc_id;
                SET @RowsAffected = @@ROWCOUNT;
                IF @RowsAffected = 0
                BEGIN
                    SET @ErrorCode = 404; -- Not Found
                    SET @ErrorMsg  = 'Document not found.';
                END
                ELSE
                BEGIN
                    SET @ErrorCode = 200; -- OK
                    SET @ErrorMsg  = @document_name + ' rejected due to ' + @reject_Reason + '.';
                END
            END
            COMMIT TRAN;
        END
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRAN;
        -- Make sure nothing from a rolled-back activation leaks into the response.
        SET @TempPassword = NULL;
        SET @MobileNumber = NULL;
        SET @Email        = NULL;
        SET @ErrorCode = 500; -- Internal Server Error
        SET @ErrorMsg  = ERROR_MESSAGE();
    END CATCH
    -- ------------------------------------------------------------
    -- Step 5: Return the response as JSON
    -- ------------------------------------------------------------
    SELECT
        @ErrorCode AS StatusCode,
        CASE @ErrorCode
            WHEN 200 THEN 'OK'
            WHEN 201 THEN 'Created'
            WHEN 400 THEN 'Bad Request'
            WHEN 401 THEN 'Unauthorized'
            WHEN 403 THEN 'Forbidden'
            WHEN 404 THEN 'Not Found'
            WHEN 500 THEN 'Internal Server Error'
            ELSE 'Unknown'
        END AS Status,
        @ErrorMsg AS Message,
        JSON_QUERY(
            CASE WHEN @TempPassword IS NOT NULL THEN
                (SELECT @TempPassword AS TempPassword,
                        @MobileNumber AS MobileNumber,
                        @Email        AS Email
                 FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
            END
        ) AS Data
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
END
GO
