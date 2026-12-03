/****** Object:  StoredProcedure [dbo].[USP_User_Add_Society]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Himasaiteja
-- Created:     himasaiteja 
-- Create date: 08-Oct-2026
-- Modified:    08-Oct-2026 - himasaiteja
-- Modified:    
-- Description: Registers a logged-in user against a society unit (flat).
--              Steps performed:
--                1. Sanitises and validates all mandatory inputs.
--                2. Resolves the user from the session/refresh token.
--                3. Loads the user and checks state (mail/mobile verified, active).
--                4. Validates society, tower, floor, unit, role and KYC document.
--                5. Rejects duplicate registrations (409):
--                     5.1 same user + same role + same unit
--                     5.2 same user + any other role for the same unit
--                6. In ONE transaction inserts:
--                     Niv_Residents -> Niv_Units_Ownership ->
--                     Niv_User_Roles -> NIV_User_Role_Details
--                   All new records are created with status 'P' (Pending
--                   approval), except ownership which keeps 'A' as before.
--
-- Parameters:  @user_token     - Session or refresh token of the logged-in user
--              @cont_code      - Country id
--              @state_code     - State id
--              @city           - City name
--              @soc_id         - Society id
--              @tower_id       - Tower id
--              @floor          - Floor id
--              @unitid         - Unit (flat) id
--              @user_type      - Role id requested (owner/tenant etc.)
--              @user_sub_role  - Sub role id
--              @user_cat       - Category id (0/NULL -> stored as NULL)
--              @documentid     - KYC document name id
--              @documenturl    - KYC document content (NOT persisted here, see notes)
--              @ipadd          - Client IP address (audit)
--              @dinfo          - Client device information (audit)
--
-- Returns:     Single-row, single-column JSON (column name: ResponseJson):
--              {
--                "success"    : true | false,
--                "statusCode" : 201 | 400 | 401 | 403 | 404 | 409 | 500,
--                "message"    : "human readable message",
--                "data"       : { "residentId": 0, "userRoleId": 0 },
--                "errors"     : [ { "field": "", "code": "", "message": "" } ],
--                "meta"       : { "timestamp": "2026-10-08T10:00:00Z" }
--              }
--
-- HTTP codes used:
--              201 Created            - registration submitted
--              400 Bad Request        - missing / invalid input
--              401 Unauthorized       - session missing, invalid or expired
--              403 Forbidden          - user not verified / not active
--              404 Not Found          - society/tower/floor/unit/role/document not found
--              409 Conflict           - registration already exists
--              500 Internal Error     - unexpected failure (transaction rolled back)
--
-- Change log:
--   08-Oct-2026  Venkata Ramana  Initial rewrite: TRY/CATCH + transaction,
--                                standard JSON envelope, HTTP status codes,
--                                validation short-circuit, bug fixes,
--                                spelling corrections.
--   08-Oct-2026  Venkata Ramana  Added same-role-for-same-unit duplicate check
--                                (409 ROLE_ALREADY_ASSIGNED). CATCH now maps
--                                unique-index violations (2601/2627) to 409.
--   08-Oct-2026  Venkata Ramana  Success message changed to 'Unit added
--                                successfully and is pending approval' (the
--                                call adds an existing user to another unit,
--                                possibly in another society).
-- =============================================
CREATE PROCEDURE [dbo].[USP_User_Add_Society]
    @user_token     VARCHAR(MAX),
    @cont_code      BIGINT,
    @state_code     BIGINT,
    @city           VARCHAR(100),
    @soc_id         BIGINT,
    @tower_id       BIGINT,
    @floor          BIGINT,
    @unitid         BIGINT,
    @user_type      BIGINT,
    @user_sub_role  BIGINT,
    @user_cat       BIGINT,
    @documentid     BIGINT,
    @documenturl    VARBINARY(MAX),
    @ipadd          VARCHAR(200),
    @dinfo          VARCHAR(200)
AS
BEGIN
    -- Prevents extra "rows affected" result sets from interfering with the JSON output.
    SET NOCOUNT ON;
    -- Any run-time error automatically dooms the transaction (safer rollback).
    SET XACT_ABORT ON;
    ------------------------------------------------------------------
    -- Response variables
    ------------------------------------------------------------------
    DECLARE @StatusCode   INT           = NULL;     -- HTTP status code
    DECLARE @Message      VARCHAR(500)  = NULL;     -- human-readable message
    DECLARE @ErrorField   VARCHAR(100)  = NULL;     -- offending input
    DECLARE @ErrorCode    VARCHAR(50)   = NULL;     -- machine-readable error code
    DECLARE @DataJson     NVARCHAR(MAX) = N'{}';    -- payload on success
    DECLARE @ErrorsJson   NVARCHAR(MAX) = N'[]';    -- error list on failure
    DECLARE @ResponseJson NVARCHAR(MAX) = NULL;     -- final response
    ------------------------------------------------------------------
    -- Working variables
    ------------------------------------------------------------------
    DECLARE @uid                  BIGINT       = 0;
    DECLARE @user_mail_verified   VARCHAR(11);
    DECLARE @user_mobile_verified VARCHAR(11);
    DECLARE @user_status          VARCHAR(11);
    DECLARE @mobilenumber         VARCHAR(20);
    DECLARE @email                VARCHAR(300);
    DECLARE @role_name            VARCHAR(100);
    DECLARE @residentid           BIGINT       = 0;
    DECLARE @user_role_id         BIGINT       = 0;
    DECLARE @passphrase           VARCHAR(10)  = 'KTS';   -- TODO: move to a secure key store
    DECLARE @ErrNumber            INT;
    BEGIN TRY
        ------------------------------------------------------------------
        -- 1. Input sanitising
        ------------------------------------------------------------------
        SET @user_token = LTRIM(RTRIM(ISNULL(@user_token, '')));
        SET @city       = LTRIM(RTRIM(ISNULL(@city, '')));
        SET @ipadd      = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo      = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        ------------------------------------------------------------------
        -- 2. Input validation (400 Bad Request / 401 Unauthorized)
        --    Only the FIRST failure is reported.
        ------------------------------------------------------------------
        IF @user_token = ''
        BEGIN
            SET @StatusCode = 401;
            SET @ErrorField = 'user_token';
            SET @ErrorCode  = 'SESSION_EXPIRED';
            SET @Message    = 'Session expired!';
        END
        ELSE IF ISNULL(@cont_code, 0) = 0
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'cont_code';
            SET @ErrorCode  = 'COUNTRY_REQUIRED';
            SET @Message    = 'Please select the country';
        END
        ELSE IF ISNULL(@state_code, 0) = 0
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'state_code';
            SET @ErrorCode  = 'STATE_REQUIRED';
            SET @Message    = 'Please select the state';
        END
        ELSE IF @city = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'city';                     -- was wrongly 'State Code'
            SET @ErrorCode  = 'CITY_REQUIRED';
            SET @Message    = 'Please select the city';
        END
        ELSE IF ISNULL(@soc_id, 0) = 0
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'soc_id';
            SET @ErrorCode  = 'SOCIETY_REQUIRED';
            SET @Message    = 'Please select the society';
        END
        ELSE IF ISNULL(@tower_id, 0) = 0
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'tower_id';
            SET @ErrorCode  = 'TOWER_REQUIRED';
            SET @Message    = 'Please select the tower';
        END
        ELSE IF ISNULL(@floor, 0) = 0
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'floor';
            SET @ErrorCode  = 'FLOOR_REQUIRED';
            SET @Message    = 'Please select the floor';
        END
        ELSE IF ISNULL(@unitid, 0) = 0
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'unitid';
            SET @ErrorCode  = 'UNIT_REQUIRED';
            SET @Message    = 'Please select the flat in the society';
        END
        ELSE IF ISNULL(@user_type, 0) = 0
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'user_type';
            SET @ErrorCode  = 'ROLE_REQUIRED';
            SET @Message    = 'Please select the role of the user';
        END
        ELSE IF ISNULL(@documentid, 0) = 0
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'documentid';
            SET @ErrorCode  = 'DOCUMENT_REQUIRED';
            SET @Message    = 'Process declined!';
        END
        ELSE IF @ipadd = ''                               -- was: @ipadd = 0 (varchar vs int)
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'ipadd';
            SET @ErrorCode  = 'IP_REQUIRED';
            SET @Message    = 'Process declined!';
        END
        ELSE IF @dinfo = ''                               -- was: @dinfo = 0 (varchar vs int)
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorField = 'dinfo';
            SET @ErrorCode  = 'DEVICE_INFO_REQUIRED';
            SET @Message    = 'Process declined!';
        END;
        IF @StatusCode IS NOT NULL GOTO BuildResponse;
        ------------------------------------------------------------------
        -- 3. Resolve user from session token (401 Unauthorized)
        --    Token may be the session token or the refresh token.
        ------------------------------------------------------------------
        SELECT @uid = ISNULL(userid, 0)
        FROM   Niv_User_Sessions WITH (NOLOCK)
        WHERE  (   CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@passphrase, session_token)) = @user_token
                OR CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@passphrase, refresh_token)) = @user_token)
          AND  expires_on >= GETDATE()
          AND  isactive   = 'A';
        IF @uid = 0
        BEGIN
            SET @StatusCode = 401;
            SET @ErrorField = 'user_token';
            SET @ErrorCode  = 'SESSION_EXPIRED';
            SET @Message    = 'Session expired!';
            GOTO BuildResponse;
        END;
        ------------------------------------------------------------------
        -- 4. Load user details (verification flags, contact info)
        ------------------------------------------------------------------
        SELECT @user_mail_verified   = email_verified,
               @user_mobile_verified = mobile_verified,
               @user_status          = isactive,
               @mobilenumber         = CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@passphrase, mobile_number)),
               @email                = CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@passphrase, email))
        FROM   Niv_Users WITH (NOLOCK)
        WHERE  id = @uid;
        IF @@ROWCOUNT = 0
        BEGIN
            SET @StatusCode = 401;
            SET @ErrorField = 'user_token';
            SET @ErrorCode  = 'USER_NOT_FOUND';
            SET @Message    = 'Session expired!';
            GOTO BuildResponse;
        END;
        ------------------------------------------------------------------
        -- 5. User state checks (403 Forbidden)
        ------------------------------------------------------------------
        IF @user_mail_verified = 'N'
        BEGIN
            SET @StatusCode = 403;
            SET @ErrorField = 'mail_verified';
            SET @ErrorCode  = 'MAIL_NOT_VERIFIED';
            SET @Message    = 'User mail is not verified';
            GOTO BuildResponse;
        END;
        IF @user_mobile_verified = 'N'
        BEGIN
            SET @StatusCode = 403;
            SET @ErrorField = 'mobile_verified';
            SET @ErrorCode  = 'MOBILE_NOT_VERIFIED';
            SET @Message    = 'User mobile is not verified';
            GOTO BuildResponse;
        END;
        IF @user_status = 'N'
        BEGIN
            SET @StatusCode = 403;
            SET @ErrorField = 'user_status';
            SET @ErrorCode  = 'USER_NOT_ACTIVE';
            SET @Message    = 'User is not in active state!';
            GOTO BuildResponse;
        END;
        ------------------------------------------------------------------
        -- 6. Master data checks (404 Not Found)
        ------------------------------------------------------------------
        -- 6.1 Society
        IF NOT EXISTS (SELECT 1 FROM Niv_Society_Registrations WITH (NOLOCK)
                       WHERE soc_id = @soc_id AND isactive = 'A')
        BEGIN
            SET @StatusCode = 404;
            SET @ErrorField = 'soc_id';
            SET @ErrorCode  = 'SOCIETY_NOT_ACTIVE';
            SET @Message    = 'Selected society is not in active state';
            GOTO BuildResponse;
        END;
        -- 6.2 Tower (duplicate copy of this check removed)
        IF NOT EXISTS (SELECT 1 FROM Niv_Towers WITH (NOLOCK)
                       WHERE soc_id = @soc_id AND tower_id = @tower_id AND isactive = 'A')
        BEGIN
            SET @StatusCode = 404;
            SET @ErrorField = 'tower_id';
            SET @ErrorCode  = 'TOWER_NOT_FOUND';
            SET @Message    = 'Selected tower is not present in the society';
            GOTO BuildResponse;
        END;
        -- 6.3 Floor
        IF NOT EXISTS (SELECT 1 FROM Niv_Floors WITH (NOLOCK)
                       WHERE soc_id = @soc_id AND tower_id = @tower_id
                         AND floor_id = @floor AND isactive = 'A')
        BEGIN
            SET @StatusCode = 404;
            SET @ErrorField = 'floor';
            SET @ErrorCode  = 'FLOOR_NOT_FOUND';
            SET @Message    = 'Selected floor is not present in the designated tower';
            GOTO BuildResponse;
        END;
        -- 6.4 Unit
        IF NOT EXISTS (SELECT 1 FROM Niv_Units WITH (NOLOCK)
                       WHERE units_id = @unitid AND tower_id = @tower_id
                         AND soc_id = @soc_id AND status = 'A')
        BEGIN
            SET @StatusCode = 404;
            SET @ErrorField = 'unitid';
            SET @ErrorCode  = 'UNIT_NOT_FOUND';
            SET @Message    = 'Selected unit is not present in the designated floor';
            GOTO BuildResponse;
        END;
        -- 6.5 Role (name is fetched once and reused for the KYC check)
        SELECT @role_name = name
        FROM   Niv_Roles WITH (NOLOCK)
        WHERE  role_id = @user_type AND isactive = 'A';     -- was is_active in the sub-query (wrong column)
        IF @role_name IS NULL
        BEGIN
            SET @StatusCode = 404;
            SET @ErrorField = 'user_type';
            SET @ErrorCode  = 'ROLE_NOT_ACTIVE';
            SET @Message    = 'Selected role is not in active state';
            GOTO BuildResponse;
        END;
        -- 6.6 KYC document must be configured for the selected role
        IF NOT EXISTS (SELECT 1 FROM Niv_KYC_Document_Master WITH (NOLOCK)
                       WHERE document_name_id = @documentid
                         AND user_type = 'UAS'
                         AND kyc_for   = @role_name
                         AND is_active = 'A')
        BEGIN
            SET @StatusCode = 404;
            SET @ErrorField = 'documentid';
            SET @ErrorCode  = 'DOCUMENT_NOT_ACTIVE';
            SET @Message    = 'Selected document is not in active state';
            GOTO BuildResponse;
        END;
        ------------------------------------------------------------------
        -- 7. Duplicate registration checks (409 Conflict)
        ------------------------------------------------------------------
        -- 7.1 Same user already holds the SAME ROLE for the SAME UNIT
        --     (e.g. already registered as 'Tenant' for this flat).
        --     Pending ('P') and active ('A') records both count, so a
        --     user cannot re-submit while approval is still awaited.
        IF EXISTS (SELECT 1
                   FROM   Niv_Residents WITH (NOLOCK)
                   WHERE  user_id       = @uid
                     AND  soc_id        = @soc_id
                     AND  unit_id       = @unitid
                     AND  resident_type = @user_type
                     AND  is_active     IN ('A', 'P'))
        BEGIN
            SET @StatusCode = 409;
            SET @ErrorField = 'user_type';
            SET @ErrorCode  = 'ROLE_ALREADY_ASSIGNED';
            SET @Message    = 'User already has the selected role for this unit';
            GOTO BuildResponse;
        END;
        -- 7.2 Same user already registered for the unit under ANY other role
        --     (remove this check if one user may legitimately hold two
        --      different roles in the same unit).
        IF EXISTS (SELECT 1
                   FROM   Niv_Residents WITH (NOLOCK)
                   WHERE  user_id   = @uid
                     AND  soc_id    = @soc_id
                     AND  unit_id   = @unitid
                     AND  is_active IN ('A', 'P'))
        BEGIN
            SET @StatusCode = 409;
            SET @ErrorField = 'unitid';
            SET @ErrorCode  = 'ALREADY_REGISTERED';
            SET @Message    = 'User is already registered (or pending approval) for this unit';
            GOTO BuildResponse;
        END;
        ------------------------------------------------------------------
        -- 8. Persist data - all or nothing
        ------------------------------------------------------------------
        BEGIN TRANSACTION;
            ----------------------------------------------------------
            -- 8.1 Resident (status 'P' = pending approval)
            ----------------------------------------------------------
            INSERT INTO Niv_Residents WITH (ROWLOCK)
            (
                user_id, soc_id, unit_id, resident_type, relationship,
                mobile_number, email, primary_contact_id,
                move_in_date, move_out_date, is_active
            )
            VALUES
            (
                @uid, @soc_id, @unitid, @user_type, 'SELF',
                ENCRYPTBYPASSPHRASE(@passphrase, @mobilenumber),
                ENCRYPTBYPASSPHRASE(@passphrase, @email),
                @uid,
                GETDATE(), CAST(0 AS DATETIME), 'P'
            );
            SET @residentid = CAST(SCOPE_IDENTITY() AS BIGINT);
            ----------------------------------------------------------
            -- 8.2 Unit ownership
            ----------------------------------------------------------
            INSERT INTO Niv_Units_Ownership WITH (ROWLOCK)
            (
                unit_id, resident_id, start_date, end_date, is_primary
            )
            VALUES
            (
                @unitid, @residentid, GETDATE(), CAST(0 AS DATETIME), 'A'
            );
            ----------------------------------------------------------
            -- 8.3 User role (status 'P' = pending approval)
            ----------------------------------------------------------
            INSERT INTO Niv_User_Roles WITH (ROWLOCK)
            (
                user_id, role_id, society_id, assigned_at, updated_on, isactive
            )
            VALUES
            (
                @uid, @user_type, @soc_id, GETDATE(), CAST(0 AS DATETIME), 'P'
            );
            SET @user_role_id = CAST(SCOPE_IDENTITY() AS BIGINT);
            ----------------------------------------------------------
            -- 8.4 User role details (sub role / category)
            --     user_role_id references the Niv_User_Roles row, NOT the user id.
            --     An unused category is stored as NULL (not 0).
            ----------------------------------------------------------
            INSERT INTO NIV_User_Role_Details WITH (ROWLOCK)
            (
                user_role_id, sub_role_id, Category_id,
                assigned_on, updated_on, isactive
            )
            VALUES
            (
                @user_role_id, @user_sub_role, NULLIF(@user_cat, 0),
                GETDATE(), CAST(0 AS DATETIME), 'P'
            );
        COMMIT TRANSACTION;
        ------------------------------------------------------------------
        -- 9. Success payload (201 Created)
        ------------------------------------------------------------------
        SET @StatusCode = 201;
        SET @Message    = 'Unit added successfully and is pending approval';
        --SET @DataJson   = (
                          --  SELECT @residentid   AS residentId,
                          --         @user_role_id AS userRoleId
                          --  FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                          --);
    END TRY
    BEGIN CATCH
        -- Capture the error number before any other statement changes it.
        SET @ErrNumber = ERROR_NUMBER();
        ------------------------------------------------------------------
        -- Roll back anything that was started (XACT_STATE: 1 = committable, -1 = doomed)
        ------------------------------------------------------------------
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        IF @ErrNumber IN (2601, 2627)
        BEGIN
            -- Unique index violation: a concurrent request created the same
            -- registration between the duplicate check and the insert.
            SET @StatusCode = 409;
            SET @ErrorField = 'user_type';
            SET @ErrorCode  = 'ROLE_ALREADY_ASSIGNED';
            SET @Message    = 'User already has the selected role for this unit';
        END
        ELSE
        BEGIN
            -- Internal details are NOT returned to the client (security).
            -- TODO: log ERROR_NUMBER(), ERROR_MESSAGE(), ERROR_LINE() to an error-log table.
            SET @StatusCode = 500;
            SET @ErrorField = 'server';
            SET @ErrorCode  = 'INTERNAL_ERROR_' + CAST(@ErrNumber AS VARCHAR(10));
            SET @Message    = 'Something went wrong while processing your request. Please try again later';
        END;
    END CATCH;
    ----------------------------------------------------------------------
    -- 10. Build the standard JSON response (single exit point)
    ----------------------------------------------------------------------
    BuildResponse:
    IF @StatusCode >= 400
        SET @ErrorsJson = (
                            SELECT @ErrorField AS field,
                                   @ErrorCode  AS code,
                                   @Message    AS message
                            FOR JSON PATH
                          );
    SET @ResponseJson = (
                          SELECT CAST(CASE WHEN @StatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS success,
                                 @StatusCode                                                              AS statusCode,
                                 @Message                                                                 AS message,
                                 JSON_QUERY(@DataJson)                                                    AS data,
                                 JSON_QUERY(@ErrorsJson)                                                  AS errors,
                                 CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z'                        AS [meta.timestamp]
                          FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                        );
    SELECT @ResponseJson AS ResponseJson;
END
GO
