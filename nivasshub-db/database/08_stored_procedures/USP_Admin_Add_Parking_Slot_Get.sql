/****** Object:  StoredProcedure [dbo].[USP_Admin_Add_Parking_Slot_Get]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-11-05
-- Modified:    
-- Modified:    
-- Description: Loads the data for the "Add Parking Slot" admin screen:
--              the active societies (with their active towers) and the
--              parking slot types.
--
--              Flow:
--                1. Normalize and validate the inputs.
--                2. Validate the admin session (dbo.fn_ValidateAdminSession).
--                3. Authorize the role (ANY required permission is enough).
--                4. Resolve the society scope (super admin = all societies).
--                5. Load the data (dbo.fn_GetSocietyTowerSlotData).
--                6. On success, write an audit row (Niv_Admin_Audit_Logs)
--                   inside a transaction.
--                7. On any unexpected error, roll back, write a row to
--                   Niv_Error_Log and return a generic 500 with a traceId.
--
-- Parameters:  @SessionToken VARCHAR(MAX)   - Session token of the logged-in admin (required).
--              @IpAddress    VARCHAR(250)   - Client IP address, max 45 characters (required).
--              @DeviceInfo   VARCHAR(250)   - Client device / user agent (required).
--              @JsonOutput   NVARCHAR(MAX)  - OUTPUT. JSON response envelope.
--
-- Returns:     @JsonOutput (OUTPUT) JSON document:
--              {
--                "success"    : true | false,
--                "statusCode" : 200 | 400 | 401 | 403 | 404 | 500,
--                "message"    : "<human readable message>",
--                "data"       : { "societies": [ { ..., "towers": [ ... ] } ],
--                                 "slotTypes": [ ... ] } | null,
--                "error"      : { "code": "<MACHINE_CODE>",
--                                 "traceId": "<guid, 500 only>" } | null,
--                "timestamp"  : "<UTC, ISO 8601>"
--              }
--
-- HTTP codes:  200 OK            - Data retrieved successfully.
--              400 Bad Request   - A required input is missing or invalid.
--              401 Unauthorized  - Session is missing, invalid or expired.
--              403 Forbidden     - Role lacks permission, or no society assigned.
--              404 Not Found     - Society data not found.
--              500 Server Error  - Unexpected error (logged in Niv_Error_Log).
--
-- Usage:       DECLARE @Json NVARCHAR(MAX);
--              EXEC dbo.USP_Admin_Add_Parking_Slot_Get
--                   @SessionToken = 'token',
--                   @IpAddress    = '10.0.0.1',
--                   @DeviceInfo   = 'Chrome/120',
--                   @JsonOutput   = @Json OUTPUT;
--              SELECT @Json;
--
-- Change log
-- ---------------------------------------------------------------------------
-- Date         Author            Description
-- ---------------------------------------------------------------------------
-- 2026-11-05   Venkata Ramana    Initial version.
-- 
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Admin_Add_Parking_Slot_Get]
    @SessionToken VARCHAR(MAX),
    @IpAddress    VARCHAR(250),
    @DeviceInfo   VARCHAR(250),
    @JsonOutput   NVARCHAR(MAX) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;      -- Any runtime error dooms the transaction and jumps to CATCH
    ---------------------------------------------------------------------
    -- Response state
    ---------------------------------------------------------------------
    DECLARE @StatusCode   INT              = 200;
    DECLARE @Message      NVARCHAR(500)    = N'Data retrieved successfully.';
    DECLARE @ErrorCode    NVARCHAR(50)     = NULL;       -- Machine-readable error code
    DECLARE @TraceId      UNIQUEIDENTIFIER = NULL;       -- Support reference (500 errors only)
    ---------------------------------------------------------------------
    -- Configuration
    ---------------------------------------------------------------------
    DECLARE @PassPhrase   VARCHAR(100)     = 'KTS';      -- TODO: move to secure storage
    DECLARE @SuperAdminId BIGINT           = 21;         -- Super admin: sees all societies
                                                         -- TODO: replace with a role / flag lookup
    DECLARE @ActiveFlag   CHAR(1)          = 'A';
    DECLARE @CurrentDate  DATETIME         = GETDATE();  -- Computed once; GETDATE() is not allowed
                                                         -- inside fn_ValidateAdminSession
    ---------------------------------------------------------------------
    -- Session and authorization state
    ---------------------------------------------------------------------
    DECLARE @AdminId      BIGINT           = NULL;       -- Admin who owns the session
    DECLARE @RoleId       BIGINT           = NULL;       -- Role of the session owner
    DECLARE @SocietyId    BIGINT           = NULL;       -- Society scope (NULL = all, super admin only)
    DECLARE @FnErrorCode  INT              = NULL;       -- Status returned by the session function
    DECLARE @FnErrorMsg   VARCHAR(500)     = NULL;       -- Message returned by the session function
    DECLARE @RowsReturned INT              = 0;          -- Row count from the session function
    ---------------------------------------------------------------------
    -- Payloads
    ---------------------------------------------------------------------
    DECLARE @FnJson       NVARCHAR(MAX)    = NULL;       -- Raw response of fn_GetSocietyTowerSlotData
    DECLARE @FnStatus     INT              = NULL;       -- statusCode inside @FnJson
    DECLARE @DataJson     NVARCHAR(MAX)    = NULL;       -- "data" node of the envelope
    DECLARE @ErrorJson    NVARCHAR(MAX)    = NULL;       -- "error" node of the envelope
    ---------------------------------------------------------------------
    -- Error capture (filled in the CATCH block)
    ---------------------------------------------------------------------
    DECLARE @ErrNumber    INT              = NULL;
    DECLARE @ErrMessage   NVARCHAR(4000)   = NULL;
    DECLARE @ErrLine      INT              = NULL;
    DECLARE @LogFailed    BIT              = 0;          -- Set if writing to Niv_Error_Log failed
    DECLARE @ProcName     NVARCHAR(400)    =
        QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    ---------------------------------------------------------------------
    -- Permissions that allow viewing the Add Parking Slot screen (ANY of these)
    -- TODO: move to a permission-to-screen mapping table
    ---------------------------------------------------------------------
    DECLARE @RequiredPermission TABLE (permission_id BIGINT NOT NULL PRIMARY KEY);
    INSERT INTO @RequiredPermission (permission_id)
    VALUES (6), (26), (46), (66);
    BEGIN TRY
        -----------------------------------------------------------------
        -- Step 1: Normalize and validate the inputs
        -----------------------------------------------------------------
        SET @SessionToken = LTRIM(RTRIM(ISNULL(@SessionToken, '')));
        SET @IpAddress    = LTRIM(RTRIM(ISNULL(@IpAddress, '')));
        SET @DeviceInfo   = LTRIM(RTRIM(ISNULL(@DeviceInfo, '')));
        IF @SessionToken = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = N'SESSION_TOKEN_REQUIRED';
            SET @Message    = N'Session token is required.';
        END
        ELSE IF @IpAddress = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = N'IP_ADDRESS_REQUIRED';
            SET @Message    = N'IP address is required.';
        END
        ELSE IF LEN(@IpAddress) > 45            -- audit column ip_address is VARCHAR(45)
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = N'IP_ADDRESS_INVALID';
            SET @Message    = N'IP address is invalid.';
        END
        ELSE IF @DeviceInfo = ''
        BEGIN
            SET @StatusCode = 400;
            SET @ErrorCode  = N'DEVICE_INFO_REQUIRED';
            SET @Message    = N'Device information is required.';
        END;
        -----------------------------------------------------------------
        -- Step 2: Validate the admin session
        -----------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @AdminId     = v.AdminUserId,
                   @RoleId      = v.RoleId,
                   @FnErrorCode = v.ErrorCode,
                   @FnErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@SessionToken, @PassPhrase, @CurrentDate) AS v;
            SET @RowsReturned = @@ROWCOUNT;     -- Capture immediately, before any other statement
            IF @RowsReturned = 0 OR @FnErrorCode IS NULL
            BEGIN
                -- Function returned nothing: treat as an invalid session
                SET @StatusCode = 401;
                SET @ErrorCode  = N'SESSION_INVALID';
                SET @Message    = N'Invalid or expired session.';
            END
            ELSE IF @FnErrorCode <> 200
            BEGIN
                -- Pass through the function's verdict (e.g. 401 expired),
                -- but never let an out-of-range value leak out as an HTTP code.
                SET @StatusCode = CASE WHEN @FnErrorCode BETWEEN 400 AND 499
                                       THEN @FnErrorCode
                                       ELSE 401
                                  END;
                SET @ErrorCode  = N'SESSION_VALIDATION_FAILED';
                SET @Message    = ISNULL(CONVERT(NVARCHAR(500), @FnErrorMsg), N'Session validation failed.');
            END
            ELSE IF @AdminId IS NULL OR @RoleId IS NULL
            BEGIN
                -- A "valid" session without an admin or role must not continue.
                -- A NULL admin id would bypass the society restriction further down.
                SET @StatusCode = 401;
                SET @ErrorCode  = N'SESSION_INVALID';
                SET @Message    = N'Invalid or expired session.';
            END;
        END;
        -----------------------------------------------------------------
        -- Step 3: Authorize the role (ANY required permission is enough)
        -----------------------------------------------------------------
        IF @StatusCode = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Role_Permissions AS rp      -- No NOLOCK: authorization needs committed data
                                  INNER JOIN @RequiredPermission AS rq
                                          ON rq.permission_id = rp.permission_id
                           WHERE  rp.role_id = @RoleId)
        BEGIN
            SET @StatusCode = 403;
            SET @ErrorCode  = N'FORBIDDEN';
            SET @Message    = N'You are not allowed to perform this operation.';
        END;
        -----------------------------------------------------------------
        -- Step 4: Resolve the society scope (super admin sees all societies)
        -----------------------------------------------------------------
        IF @StatusCode = 200 AND @AdminId <> @SuperAdminId
        BEGIN
            SELECT TOP (1)
                   @SocietyId = au.society_id
            FROM   dbo.Niv_Admin_Users AS au                          -- No NOLOCK: used for authorization
            WHERE  au.admin_user_id = @AdminId
              AND  au.is_active     = @ActiveFlag;
            -- NULL here would otherwise be read as "all societies": deny instead.
            IF @SocietyId IS NULL
            BEGIN
                SET @StatusCode = 403;
                SET @ErrorCode  = N'SOCIETY_NOT_ASSIGNED';
                SET @Message    = N'No active society is assigned to this admin.';
            END;
        END;
        -----------------------------------------------------------------
        -- Step 5: Load the societies, towers and slot types
        -----------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            SET @FnJson = dbo.fn_GetSocietyTowerSlotData(@AdminId, @SocietyId);
            IF @FnJson IS NULL OR ISJSON(@FnJson) = 0
            BEGIN
                -- Unusable payload: server-side fault. Raised here so that the
                -- CATCH block logs it and generates the traceId in one place.
                THROW 50001, N'fn_GetSocietyTowerSlotData returned a NULL or malformed JSON payload.', 1;
            END;
            SET @FnStatus = TRY_CAST(JSON_VALUE(@FnJson, '$.statusCode') AS INT);
            IF @FnStatus IS NULL
            BEGIN
                THROW 50002, N'fn_GetSocietyTowerSlotData returned a payload without a statusCode.', 1;
            END
            ELSE IF @FnStatus <> 200
            BEGIN
                -- Pass the function's client-side verdict through (400 / 404)
                IF @FnStatus NOT BETWEEN 400 AND 499
                BEGIN
                    THROW 50003, N'fn_GetSocietyTowerSlotData returned an unexpected statusCode.', 1;
                END;
                SET @StatusCode = @FnStatus;
                SET @ErrorCode  = ISNULL(CONVERT(NVARCHAR(50), JSON_VALUE(@FnJson, '$.errors[0].code')),
                                         N'DATA_REQUEST_FAILED');
                SET @Message    = ISNULL(CONVERT(NVARCHAR(500), JSON_VALUE(@FnJson, '$.message')),
                                         N'Unable to retrieve data.');
            END
            ELSE
            BEGIN
                SET @DataJson = JSON_QUERY(@FnJson, '$.data');
                IF @DataJson IS NULL
                BEGIN
                    SET @StatusCode = 404;
                    SET @ErrorCode  = N'DATA_NOT_FOUND';
                    SET @Message    = N'Society data not found.';
                END;
            END;
        END;
        -----------------------------------------------------------------
        -- Step 6: Audit the successful read (atomic with the response)
        -----------------------------------------------------------------
        IF @StatusCode = 200
        BEGIN
            BEGIN TRANSACTION;
            INSERT INTO dbo.Niv_Admin_Audit_Logs
                   (admin_user_id, society_id, [action], module_name, entity_type,
                    entity_id, old_value_json, new_value_json, ip_address, user_agent, created_at)
            VALUES (@AdminId, @SocietyId, 'VIEW', 'Admin - Add Parking Slot', 'SOCIETY',
                    @SocietyId, NULL, NULL, @IpAddress, @DeviceInfo, GETDATE());
            COMMIT TRANSACTION;
        END;
    END TRY
    BEGIN CATCH
        -----------------------------------------------------------------
        -- Roll back first so the error log row below is never undone
        -----------------------------------------------------------------
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SELECT @ErrNumber  = ERROR_NUMBER(),
               @ErrMessage = ERROR_MESSAGE(),
               @ErrLine    = ERROR_LINE();
        SET @StatusCode = 500;
        SET @ErrorCode  = N'INTERNAL_SERVER_ERROR';
        SET @TraceId    = NEWID();
        SET @Message    = N'An unexpected error occurred. Please contact support with the trace id.';
        SET @DataJson   = NULL;
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@TraceId, @ProcName, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- Logging must never mask the original failure
            SET @LogFailed = 1;
        END CATCH;
    END CATCH;
    ---------------------------------------------------------------------
    -- Build the error node (internal details are never exposed to the client)
    ---------------------------------------------------------------------
    IF @StatusCode <> 200
    BEGIN
        SET @ErrorJson =
        (
            SELECT @ErrorCode                       AS code,
                   CONVERT(VARCHAR(36), @TraceId)   AS traceId
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END;
    ---------------------------------------------------------------------
    -- Build the response envelope
    ---------------------------------------------------------------------
    SET @JsonOutput =
    (
        SELECT CAST(CASE WHEN @StatusCode = 200 THEN 1 ELSE 0 END AS BIT) AS success,
               @StatusCode                                                AS statusCode,
               @Message                                                   AS message,
               JSON_QUERY(@DataJson)                                      AS data,
               JSON_QUERY(@ErrorJson)                                     AS error,
               CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z'          AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
END
GO
