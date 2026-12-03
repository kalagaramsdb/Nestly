/****** Object:  StoredProcedure [dbo].[USP_Admin_Guard_KYC_Documents_GET]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 24-Oct-2026
-- Modified:    Venkata Ramana
-- Modified:    24-Oct-2026 (see Change log below)
-- Description: Returns the list of vendor KYC documents that are pending
--              review, for the Admin "Register Guard" screen.
--
--              Processing steps:
--                1. Validate input (session token must be supplied).
--                2. Authenticate the caller via dbo.fn_ValidateAdminSession.
--                3. Authorize the caller: the caller's role must hold at
--                   least ONE of the permissions in @RequiredPermission.
--                4. Fetch the pending KYC documents as JSON from
--                   dbo.fn_GetPendingVendorKYCDocuments and validate it.
--                5. Return a single JSON response envelope.
--
-- Parameters:
--              @session_token  VARCHAR(512)  Admin session token (required).
--
-- Returns:     A single row with one column [ResponseJson] (NVARCHAR(MAX)),
--              shaped as the standard response envelope:
--
--              {
--                "success"     : true | false,
--                "statusCode"  : 200 | 400 | 401 | 403 | 500,
--                "message"     : "Human readable message",
--                "data"        : [ ...pending KYC documents... ] | null,
--                "referenceId" : "GUID" | null,   -- support reference, only on 500
--                "timestamp"   : "yyyy-MM-ddTHH:mm:ss.fffffffZ"   -- UTC, ISO 8601
--              }
--
--              Status codes used:
--                200 OK            - Success (data may be an empty array when
--                                    there are no pending documents).
--                400 Bad Request   - Session token missing/blank.
--                401 Unauthorized  - Session invalid or expired.
--                403 Forbidden     - Role lacks the required permission.
--                500 Internal Err. - Unexpected error or malformed KYC JSON.
--
-- Change log:
--   Date         Author          Description
--   -----------  --------------  ------------------------------------------
--   24-Oct-2026 Venkata Ramana Initial version.
--   24-Oct-2026  Venkata Ramana  - Removed the leftover SSMS template line
--                                  (SELECT <@Param1, sysname, @p1> ...) that
--                                  made the procedure invalid and returned
--                                  nothing to the caller.
--                                - Added the JSON response envelope (success,
--                                  statusCode, message, data, referenceId,
--                                  timestamp) returned via a single SELECT.
--                                - Added SET XACT_ABORT ON, TRY...CATCH and
--                                  BEGIN/COMMIT/ROLLBACK TRANSACTION.
--                                - Fixed copy-paste messages/comments that
--                                  referred to "Country master"; they now
--                                  refer to KYC documents.
--                                - "No pending documents" now returns
--                                  200 + empty array instead of 404
--                                  (empty collection is not an error).
--                                - Captured @@ROWCOUNT immediately after the
--                                  session SELECT so it cannot be reset.
--                                - Generated @ReferenceId for every 500 error
--                                  and kept internal error text out of the
--                                  response (security).
--                                - Corrected misspelt words and normalized
--                                  naming (PascalCase variables) and
--                                  indentation (4 spaces).
--                                - Replaced CREATE with CREATE OR ALTER so
--                                  the script is re-runnable.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Admin_Guard_KYC_Documents_GET]
    @session_token VARCHAR(512)
AS
BEGIN
    --------------------------------------------------------------
    -- Session settings
    --  NOCOUNT   : suppress "rows affected" messages so they do not
    --              interfere with the result set read by the caller.
    --  XACT_ABORT: any run-time error dooms the transaction and
    --              control passes to the CATCH block.
    --------------------------------------------------------------
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    --------------------------------------------------------------
    -- Variable declarations
    --------------------------------------------------------------
    -- Response values
    DECLARE @StatusCode     INT              = 200;                -- HTTP status code of the response
    DECLARE @Message        NVARCHAR(500)    = N'Success';         -- Response message
    DECLARE @ReferenceId    UNIQUEIDENTIFIER = NULL;               -- Support reference (only for 500 errors)
    DECLARE @KycJson        NVARCHAR(MAX)    = NULL;               -- Pending KYC documents payload
    DECLARE @ResponseJson   NVARCHAR(MAX)    = NULL;               -- Final response envelope
    -- Session validation
    DECLARE @PassPhrase     VARCHAR(100)     = 'KTS';              -- TODO: move to secure storage (never hard-code secrets)
    DECLARE @CurrentDate    DATETIME         = GETDATE();          -- Computed once; GETDATE() is not allowed inside
                                                                   -- fn_ValidateAdminSession
    DECLARE @RoleId         BIGINT           = NULL;               -- Role of the session owner (used for authorization)
    DECLARE @FnErrorCode    INT              = NULL;               -- Status returned by the session function
    DECLARE @FnErrorMsg     VARCHAR(500)     = NULL;               -- Message returned by the session function
    DECLARE @RowCount       INT              = 0;                  -- Rows returned by the session function
    -- Error details (captured in CATCH, for logging only - never returned to the caller)
    DECLARE @ErrNumber      INT              = NULL;
    DECLARE @ErrMessage     NVARCHAR(4000)   = NULL;
    DECLARE @ErrLine        INT              = NULL;
    -- Permissions that allow viewing the Register Guard screen (ANY of these).
    DECLARE @RequiredPermission TABLE
    (
        permission_id BIGINT NOT NULL PRIMARY KEY
    );
    INSERT INTO @RequiredPermission (permission_id)
    VALUES (3), (23), (43), (63);
    BEGIN TRY
        BEGIN TRANSACTION;
        --------------------------------------------------------------
        -- Step 1: Input validation
        --------------------------------------------------------------
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 400;      -- Bad Request
            SET @Message    = N'Session token is required.';
        END
        --------------------------------------------------------------
        -- Step 2: Session validation (authentication)
        --------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @RoleId      = v.RoleId,
                   @FnErrorCode = v.ErrorCode,
                   @FnErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDate) AS v;
            SET @RowCount = @@ROWCOUNT;     -- Capture immediately; the next statement would reset it
            IF @RowCount = 0 OR @FnErrorCode IS NULL
            BEGIN
                -- Function returned nothing: treat as an invalid session
                SET @StatusCode = 401;      -- Unauthorized
                SET @Message    = N'Invalid or expired session.';
            END
            ELSE IF @FnErrorCode <> 200
            BEGIN
                -- Pass through the function's verdict (e.g. 401 expired)
                SET @StatusCode = @FnErrorCode;
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
            END
        END
        --------------------------------------------------------------
        -- Step 3: Authorization (role must hold at least one permission)
        --------------------------------------------------------------
        IF @StatusCode = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Role_Permissions AS rp          -- No NOLOCK: authorization needs committed data
                                  INNER JOIN @RequiredPermission AS rq
                                          ON rq.permission_id = rp.permission_id
                           WHERE  rp.role_id = @RoleId)
        BEGIN
            SET @StatusCode = 403;          -- Forbidden
            SET @Message    = N'You are not allowed to perform this operation.';
        END
        --------------------------------------------------------------
        -- Step 4: Fetch and validate the pending KYC documents
        --------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SET @KycJson = dbo.fn_GetPendingVendorKYCDocuments();
            IF @KycJson IS NULL OR LTRIM(RTRIM(@KycJson)) = N''
            BEGIN
                -- Nothing pending is a valid outcome: return 200 with an empty list
                SET @KycJson = N'[]';
                SET @Message = N'No pending KYC documents found.';
            END
            ELSE IF ISJSON(@KycJson) = 0
            BEGIN
                -- Data source returned invalid JSON: server-side fault
                SET @StatusCode  = 500;     -- Internal Server Error
                SET @ReferenceId = NEWID();
                SET @Message     = N'KYC documents data is malformed.';
                SET @KycJson     = NULL;
            END
        END
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        -- Roll back any open transaction (XACT_STATE() = -1 means it is uncommittable)
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @ErrNumber   = ERROR_NUMBER();
        SET @ErrMessage  = ERROR_MESSAGE();
        SET @ErrLine     = ERROR_LINE();
        SET @StatusCode  = 500;             -- Internal Server Error
        SET @ReferenceId = NEWID();         -- Support reference to correlate with the error log
        SET @Message     = N'An unexpected error occurred. Please contact support with the reference id.';
        SET @KycJson     = NULL;
        -- TODO: write @ReferenceId, @ErrNumber, @ErrMessage, @ErrLine and
        --       OBJECT_NAME(@@PROCID) to the application error-log table.
        --       Internal error details must NOT be returned to the caller.
    END CATCH;
    --------------------------------------------------------------
    -- Step 5: Build the response envelope and return it
    --------------------------------------------------------------
    SET @ResponseJson =
    (
        SELECT CAST(CASE WHEN @StatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS [success],
               @StatusCode                                                              AS [statusCode],
               @Message                                                                 AS [message],
               JSON_QUERY(@KycJson)                                                     AS [data],
               @ReferenceId                                                             AS [referenceId],
               CONVERT(VARCHAR(33), SYSUTCDATETIME(), 127) + 'Z'                        AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS ResponseJson;
END
GO
