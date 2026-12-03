/****** Object:  StoredProcedure [dbo].[USP_Society_Parking_Slots_Get]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:        Venkata Ramana
-- Created By:    Venkata Ramana
-- Create Date:   2026-10-10
-- Modified By:   Venkata Ramana
-- Modified Date: 2026-10-10
-- Description:   Returns the parking structure (tower > level > zone > slot)
--                for the societies the logged-in admin is allowed to see.
--
--                Flow:
--                  1. Validate the session token (present, valid, not expired).
--                  2. Resolve the society in scope:
--                       - Super admin (21)  : all active societies.
--                       - Any other admin   : only the society of their own
--                                             session. If @socid is supplied
--                                             it must match that society.
--                  3. Call dbo.FN_Society_Parking_Slots_Get and return its
--                     "data" node inside the standard response envelope.
--
--                Normalization (BCNF-style):
--                  - Each fact has one source: the admin and society come
--                    from the session, the parking data from the function.
--                  - The super admin id is held in one variable.
--                  - Response metadata (status, code, message) is kept
--                    separate from the payload (data).
--
-- Source Objects:
--                dbo.Niv_Admin_Sessions            (session store)
--                dbo.FN_Society_Parking_Slots_Get  (parking hierarchy JSON)
--
-- Parameters:
--                @session_token  VARCHAR(MAX) - Session token (required)
--                @socid          BIGINT       - Society identifier (optional;
--                                               0 = use the session society)
--
-- Returns:       One row, one column, containing a JSON document.
--
--                Success (HTTP 200):
--                {
--                  "success": true,
--                  "statusCode": 200,
--                  "errorCode": null,
--                  "message": "Parking slots retrieved successfully.",
--                  "data": { "societies": [ ... ] }
--                }
--
--                Error:
--                {
--                  "success": false,
--                  "statusCode": 401,
--                  "errorCode": "SESSION_TOKEN_INVALID",
--                  "message": "Invalid session token.",
--                  "data": null
--                }
--
-- HTTP Codes:
--                200 OK            - Data returned (may be an empty list)
--                400 Bad Request   - Invalid society id
--                401 Unauthorized  - Session token missing, invalid or expired
--                403 Forbidden     - Society does not belong to the admin
--                500 Internal Error- Unexpected failure
--
-- Usage:
--                EXEC dbo.USP_Society_Parking_Slots_Get @session_token = 'abc123';
--                EXEC dbo.USP_Society_Parking_Slots_Get @session_token = 'abc123', @socid = 101;
--
-- Notes:
--                - The procedure is read-only. The transaction is kept for
--                  consistent-error handling and costs nothing.
--                - Internal error details are not returned to the caller.
--
-- Change Log:
-- ---------------------------------------------------------------------------
-- Date          Author            Description
-- ---------------------------------------------------------------------------
-- 2026-10-10    Venkata Ramana    Initial version
-- 2026-10-10    Venkata Ramana    Added missing Finish label and JSON response
--                                 Added TRY/CATCH and transaction handling
--                                 Corrected HTTP status codes
--                                 Fixed society authorization (403 on mismatch)
--                                 Fixed super admin rejected when session has
--                                 no society
--                                 Removed double JSON envelope from function
-- ---------------------------------------------------------------------------
-- =============================================
CREATE PROCEDURE [dbo].[USP_Society_Parking_Slots_Get]
    @session_token VARCHAR(MAX),        -- Session token (required)
    @socid         BIGINT = 0           -- Society identifier (optional)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    -- -----------------------------------------------------------------
    -- Constants
    -- -----------------------------------------------------------------
    DECLARE @pass_phrase    VARCHAR(100)    = 'KTS';
    DECLARE @super_admin_id BIGINT          = 21;       -- Admin with access to all societies
    -- -----------------------------------------------------------------
    -- Response variables (default = failure)
    -- -----------------------------------------------------------------
    DECLARE @is_success     BIT             = 0;
    DECLARE @status_code    INT             = 500;
    DECLARE @error_code     VARCHAR(50)     = 'INTERNAL_ERROR';
    DECLARE @message        VARCHAR(500)    = 'An unexpected error occurred. Please try again later.';
    DECLARE @data           NVARCHAR(MAX)   = NULL;
    -- -----------------------------------------------------------------
    -- Working variables
    -- -----------------------------------------------------------------
    DECLARE @admin_uid          BIGINT;             -- Admin from the session
    DECLARE @session_soc_id     BIGINT;             -- Society from the session
    DECLARE @session_expiry     DATETIME;           -- Session expiry time
    DECLARE @target_soc_id      BIGINT;             -- Society in scope for the request
    DECLARE @parking_json       NVARCHAR(MAX);      -- Raw JSON from the function
    BEGIN TRY
        BEGIN TRANSACTION;
        -- -------------------------------------------------------------
        -- Step 1: Sanitize input
        -- -------------------------------------------------------------
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @socid         = ISNULL(@socid, 0);
        IF @session_token = ''
        BEGIN
            SET @status_code = 401;
            SET @error_code  = 'SESSION_TOKEN_MISSING';
            SET @message     = 'Session token is missing.';
            GOTO Finish;
        END
        -- -------------------------------------------------------------
        -- Step 2: Validate the session
        -- -------------------------------------------------------------
        SELECT TOP (1)
            @admin_uid      = s.admin_user_id,
            @session_expiry = s.expires_at,
            @session_soc_id = s.soc_id
        FROM dbo.Niv_Admin_Sessions s
        WHERE CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@pass_phrase, s.session_token)) = @session_token
        ORDER BY s.expires_at DESC;
        -- Admin must exist; a society is mandatory only for non-super admins
        IF @admin_uid IS NULL
           OR (@admin_uid <> @super_admin_id AND ISNULL(@session_soc_id, 0) <= 0)
        BEGIN
            SET @status_code = 401;
            SET @error_code  = 'SESSION_TOKEN_INVALID';
            SET @message     = 'Invalid session token.';
            GOTO Finish;
        END
        IF @session_expiry <= GETDATE()
        BEGIN
            SET @status_code = 401;
            SET @error_code  = 'SESSION_EXPIRED';
            SET @message     = 'Session has expired. Please log in again.';
            GOTO Finish;
        END
        -- The function accepts INT parameters; reject values that do not fit
        IF @admin_uid > 2147483647 OR @socid < 0 OR @socid > 2147483647
        BEGIN
            SET @status_code = 400;
            SET @error_code  = 'SOCIETY_INVALID';
            SET @message     = 'Society identifier is invalid.';
            GOTO Finish;
        END
        -- -------------------------------------------------------------
        -- Step 3: Resolve the society in scope
        -- -------------------------------------------------------------
        IF @admin_uid = @super_admin_id
        BEGIN
            -- Super admin: all societies
            SET @target_soc_id = NULL;
        END
        ELSE
        BEGIN
            -- Other admins: restricted to their own session society
            IF @socid > 0 AND @socid <> @session_soc_id
            BEGIN
                SET @status_code = 403;
                SET @error_code  = 'SOCIETY_ACCESS_DENIED';
                SET @message     = 'You do not have access to the requested society.';
                GOTO Finish;
            END
            SET @target_soc_id = @session_soc_id;
        END
        -- -------------------------------------------------------------
        -- Step 4: Fetch the parking hierarchy
        -- -------------------------------------------------------------
        SET @parking_json = dbo.FN_Society_Parking_Slots_Get
                            (
                                CONVERT(INT, @admin_uid),
                                CONVERT(INT, @target_soc_id)
                            );
        IF ISJSON(@parking_json) = 0
           OR ISNULL(JSON_VALUE(@parking_json, '$.status'), '') <> 'success'
        BEGIN
            SET @status_code = 500;
            SET @error_code  = 'PARKING_DATA_ERROR';
            SET @message     = 'Unable to retrieve parking slots. Please try again later.';
            GOTO Finish;
        END
        -- Return only the data node; the procedure adds its own envelope
        SET @data        = JSON_QUERY(@parking_json, '$.data');
        SET @is_success  = 1;
        SET @status_code = 200;
        SET @error_code  = NULL;
        SET @message     = 'Parking slots retrieved successfully.';
        Finish:
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        -- Internal details are not exposed to the caller.
        -- Log ERROR_NUMBER(), ERROR_MESSAGE() and ERROR_LINE() here if an
        -- error log table is available.
        SET @is_success  = 0;
        SET @status_code = 500;
        SET @error_code  = 'INTERNAL_ERROR';
        SET @message     = 'An unexpected error occurred. Please try again later.';
        SET @data        = NULL;
    END CATCH
    -- -----------------------------------------------------------------
    -- Standard JSON response (single exit point)
    -- -----------------------------------------------------------------
    SELECT
        @is_success             AS [success],
        @status_code            AS [statusCode],
        @error_code             AS [errorCode],
        @message                AS [message],
        JSON_QUERY(@data)       AS [data]
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES;
END
GO
