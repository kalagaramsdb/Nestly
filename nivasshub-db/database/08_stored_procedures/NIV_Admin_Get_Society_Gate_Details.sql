/****** Object:  StoredProcedure [dbo].[NIV_Admin_Get_Society_Gate_Details]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created by:  Venkata Ramana
-- Create date: 2026-10-27
-- Modified by:
-- Modified on:
-- Description: Returns society gate details for the logged-in admin as a
--              JSON response.
--              * Super admin (AdminId = 21): all active societies, each
--                with its active gates.
--              * Any other admin: only the admin's own active society,
--                with its active gates.
--
-- Parameters:
--   @session_token VARCHAR(MAX) - Admin session token. Required.
--
-- Returns:     Single row, single column [response] (NVARCHAR(MAX) JSON):
--   {
--     "status"    : "success" | "error",
--     "code"      : HTTP status code,
--     "errorCode" : machine-readable code (null on success),
--     "message"   : human-readable message,
--     "data"      : [ { "societyId", "societyName", "gates": [ {...} ] } ] | null,
--     "meta"      : { "totalRecords", "timestamp", "referenceId" }
--   }
--
-- HTTP codes used:
--   200 OK                    - Success (an empty list is still 200).
--   400 Bad Request           - Session token missing.
--   401 Unauthorized          - Session invalid or expired.
--   403 Forbidden             - Role lacks the required permission.
--   404 Not Found             - No active society for the admin.
--   500 Internal Server Error - Unexpected failure. The message is generic;
--                               support uses meta.referenceId to find the cause.
--
-- Dependencies:
--   dbo.fn_ValidateAdminSession  - Validates the session token.
--   dbo.fn_GetSocietyGateDetails - Builds society and gate JSON.
--   dbo.Niv_Role_Permissions     - Role to permission mapping.
--   dbo.Niv_Admin_Users          - Admin to society mapping.
--
-- Notes:
--   * This procedure only reads data. The transaction is kept for
--     consistency with the team standard and is always committed or rolled back.
--   * The session token is never written to logs or returned in the response.
--
-- Change log:
-- ---------------------------------------------------------------------------
-- Date        | Author          | Description
-- ---------------------------------------------------------------------------
-- 2026-10-27  | Venkata Ramana  | Initial version.
-- 2026-10-27  | Venkata Ramana  | Added TRY...CATCH and transaction handling,
--             |                 | HTTP status codes, JSON response envelope,
--             |                 | removed template leftovers, bug fixes,
--             |                 | formatting and naming clean-up.
-- ---------------------------------------------------------------------------
-- =============================================
CREATE   PROCEDURE [dbo].[NIV_Admin_Get_Society_Gate_Details]
    @session_token VARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;      -- Any runtime error dooms the transaction and jumps to CATCH
    /* -------------------------------------------------------------------------
       Response variables
       ------------------------------------------------------------------------- */
    DECLARE @StatusCode    INT              = 200;               -- HTTP status code
    DECLARE @Message       NVARCHAR(500)    = N'Success';        -- Human-readable message
    DECLARE @ErrorCode     VARCHAR(50)      = NULL;              -- Machine-readable error code
    DECLARE @ReferenceId   UNIQUEIDENTIFIER = NULL;              -- Support reference (500 errors only)
    DECLARE @TotalRecords  INT              = 0;                 -- Number of societies returned
    DECLARE @DataJson      NVARCHAR(MAX)    = NULL;              -- "data" node of the response
    DECLARE @ResponseJson  NVARCHAR(MAX)    = NULL;              -- Final JSON envelope
    /* -------------------------------------------------------------------------
       Configuration
       ------------------------------------------------------------------------- */
    DECLARE @PassPhrase    VARCHAR(100)     = 'KTS';             -- TODO: move to secure storage (never hardcode)
    DECLARE @CurrentDate   DATETIME         = GETDATE();         -- Computed once; GETDATE() is not allowed
                                                                 -- inside fn_ValidateAdminSession
    DECLARE @SuperAdminId  BIGINT           = 21;                -- TODO: replace with a role/flag check
    /* -------------------------------------------------------------------------
       Session / authorization variables
       ------------------------------------------------------------------------- */
    DECLARE @AdminId       BIGINT           = NULL;              -- Admin who owns the session
    DECLARE @RoleId        BIGINT           = NULL;              -- Role of the session owner
    DECLARE @SocietyId     BIGINT           = NULL;              -- Society the admin belongs to
    DECLARE @FnErrorCode   INT              = NULL;              -- Status returned by the session function
    DECLARE @FnErrorMsg    VARCHAR(500)     = NULL;              -- Message returned by the session function
    /* -------------------------------------------------------------------------
       Gate details variables
       ------------------------------------------------------------------------- */
    DECLARE @GateJson      NVARCHAR(MAX)    = NULL;              -- Raw output of fn_GetSocietyGateDetails
    DECLARE @GateCode      INT              = NULL;              -- "code" read from @GateJson
    BEGIN TRY
        BEGIN TRANSACTION;
        /* ---------------------------------------------------------------------
           Step 1: Input validation
           --------------------------------------------------------------------- */
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = 'SESSION_TOKEN_REQUIRED';
            SET @Message    = N'Session token is required.';
        END
        /* ---------------------------------------------------------------------
           Step 2: Session validation
           The function returns the admin, the role and its own verdict
           (e.g. 401 when expired). If it returns no row, @FnErrorCode stays
           NULL and the session is treated as invalid.
           --------------------------------------------------------------------- */
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @AdminId     = v.AdminUserId,
                   @RoleId      = v.RoleId,
                   @FnErrorCode = v.ErrorCode,
                   @FnErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @CurrentDate) AS v;
            IF @FnErrorCode IS NULL
            BEGIN
                -- Function returned nothing: treat as an invalid session.
                SET @StatusCode = 401;
                SET @ErrorCode  = 'SESSION_INVALID';
                SET @Message    = N'Invalid or expired session.';
            END
            ELSE IF @FnErrorCode <> 200
            BEGIN
                -- Pass through the function's verdict.
                SET @StatusCode = @FnErrorCode;
                SET @ErrorCode  = 'SESSION_VALIDATION_FAILED';
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
            END
        END
        /* ---------------------------------------------------------------------
           Step 3: Authorization
           Permission ids 3, 23, 43 and 63 grant access to this operation.
           TODO: replace the hard-coded ids with named constants or a lookup.
           --------------------------------------------------------------------- */
        IF @StatusCode = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Role_Permissions AS rp
                           WHERE  rp.role_id       = @RoleId
                             AND  rp.permission_id IN (3, 23, 43, 63))
        BEGIN
            SET @StatusCode = 403;
            SET @ErrorCode  = 'FORBIDDEN';
            SET @Message    = N'You are not allowed to perform this operation.';
        END
        /* ---------------------------------------------------------------------
           Step 4: Fetch society and gate details
           * Super admin: all active societies.
           * Other admins: only their own active society.
           --------------------------------------------------------------------- */
        IF @StatusCode = 200
        BEGIN
            IF @AdminId = @SuperAdminId
            BEGIN
                SET @GateJson = dbo.fn_GetSocietyGateDetails(CONVERT(BIGINT, @SuperAdminId), NULL);
            END
            ELSE
            BEGIN
                -- Resolve the admin's active society first. A function argument
                -- cannot be a SELECT statement in T-SQL.
                SELECT TOP (1)
                       @SocietyId = au.society_id
                FROM   dbo.Niv_Admin_Users AS au
                WHERE  au.admin_user_id = @AdminId
                  AND  au.is_active     = 'A';
                IF @SocietyId IS NULL
                BEGIN
                    SET @StatusCode = 404;
                    SET @ErrorCode  = 'SOCIETY_NOT_FOUND';
                    SET @Message    = N'No active society is assigned to this admin.';
                END
                ELSE
                BEGIN
                    SET @GateJson = dbo.fn_GetSocietyGateDetails(CONVERT(BIGINT, @AdminId),
                                                                 CONVERT(BIGINT, @SocietyId));
                END
            END
        END
        /* ---------------------------------------------------------------------
           Step 5: Read the function's envelope and extract only its "data".
           The function already returns its own status/code/message wrapper;
           returning it as-is would nest one envelope inside another.
           --------------------------------------------------------------------- */
        IF @StatusCode = 200
        BEGIN
            IF ISJSON(@GateJson) <> 1
                THROW 50001, 'fn_GetSocietyGateDetails returned an invalid JSON response.', 1;
            SET @GateCode = TRY_CONVERT(INT, JSON_VALUE(@GateJson, '$.code'));
            IF @GateCode IS NULL OR @GateCode <> 200
            BEGIN
                -- Pass through the function's verdict (e.g. 400 / 404).
                SET @StatusCode = ISNULL(@GateCode, 500);
                SET @ErrorCode  = 'GATE_DETAILS_FAILED';
                SET @Message    = ISNULL(JSON_VALUE(@GateJson, '$.message'),
                                         N'Unable to retrieve gate details.');
            END
            ELSE
            BEGIN
                SET @DataJson     = JSON_QUERY(@GateJson, '$.data');
                SET @TotalRecords = ISNULL(TRY_CONVERT(INT, JSON_VALUE(@GateJson, '$.meta.totalRecords')), 0);
                SET @Message      = ISNULL(JSON_VALUE(@GateJson, '$.message'), @Message);
            END
        END
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        -- Roll back whatever is still open (XACT_STATE covers doomed transactions).
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        -- Never expose ERROR_MESSAGE() to the client; give support a reference id instead.
        SET @StatusCode   = 500;
        SET @ErrorCode    = 'INTERNAL_SERVER_ERROR';
        SET @Message      = N'An unexpected error occurred. Please contact support with the reference id.';
        SET @ReferenceId  = NEWID();
        SET @DataJson     = NULL;
        SET @TotalRecords = 0;
        -- TODO: write @ReferenceId, ERROR_NUMBER(), ERROR_MESSAGE(), ERROR_LINE() and
        --       ERROR_PROCEDURE() to your error log table (do not log the session token).
    END CATCH
    /* -------------------------------------------------------------------------
       Build the final response envelope (same shape for success and errors)
       ------------------------------------------------------------------------- */
    SET @ResponseJson =
    (
        SELECT
            CASE WHEN @StatusCode BETWEEN 200 AND 299
                 THEN 'success' ELSE 'error' END                    AS [status],
            @StatusCode                                             AS [code],
            @ErrorCode                                              AS [errorCode],
            @Message                                                AS [message],
            JSON_QUERY(@DataJson)                                   AS [data],
            @TotalRecords                                           AS [meta.totalRecords],
            CONVERT(VARCHAR(30), SYSUTCDATETIME(), 126) + 'Z'       AS [meta.timestamp],
            @ReferenceId                                            AS [meta.referenceId]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS [response];
END
GO
