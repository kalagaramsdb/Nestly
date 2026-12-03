/****** Object:  StoredProcedure [dbo].[USP_Guard_Preapproved_Get_Guest_Details_Web]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  2026-11-19
-- Modified by:
-- Modified date:
-- Description:  Returns the list of pre-approved visitors for the society that
--               the calling security guard belongs to.
--               Processing steps:
--                 1. Trim and validate the input parameters.
--                 2. Validate the IP address (IPv4 and IPv6).
--                 3. Validate the guard session token (vendor session, type 'M').
--                 4. Resolve the active guard profile for the vendor and society.
--                 5. Fetch the pre-approved visitors through
--                    dbo.fn_Get_PreApproved_Visitors_JSON.
--                 6. Return a standard JSON response envelope.
--               Any unexpected error is rolled back, written to dbo.Niv_Error_Log
--               and returned as HTTP 500 with a trace id. Internal error details
--               are never returned to the caller.
--
-- Parameters:   @guardtoken VARCHAR(1000) - Guard session token. Required.
--               @ipadd      VARCHAR(100)  - Client IP address (IPv4 or IPv6). Required.
--               @dinfo      VARCHAR(100)  - Client device information. Required.
--
-- Returns:      Single row, single column "response" (NVARCHAR(MAX)) holding JSON.
--
--               Success (HTTP 200):
--               {
--                 "status"   : "success",
--                 "code"     : 200,
--                 "message"  : "<message>",
--                 "data"     : { "society_id": <int>, "total_count": <int>, "visitors": [ ... ] },
--                 "trace_id" : "<guid>",
--                 "timestamp": "<UTC, ISO 8601>"
--               }
--
--               Error:
--               {
--                 "status"   : "error",
--                 "code"     : <HTTP status code>,
--                 "message"  : "<human readable message>",
--                 "data"     : null,
--                 "error"    : { "code": "<MACHINE_CODE>", "field": "<input name or null>" },
--                 "trace_id" : "<guid>",
--                 "timestamp": "<UTC, ISO 8601>"
--               }
--
-- HTTP codes:   200 OK                    - Visitors returned (the list may be empty)
--               400 Bad Request           - Missing or invalid input (including IP address)
--               401 Unauthorized          - Session token is missing, invalid or expired
--               403 Forbidden             - Session is not allowed, or guard profile is not active
--               500 Internal Server Error - Unexpected failure (logged in dbo.Niv_Error_Log)
--
-- Usage:        EXEC dbo.USP_Guard_Preapproved_Get_Guest_Details
--                    @guardtoken = '<token>',
--                    @ipadd      = '192.168.1.10',
--                    @dinfo      = 'Android 14 | Pixel 7';
--
-- Change log
-- ---------------------------------------------------------------------------
-- Date         Author           Description
-- ---------------------------------------------------------------------------
-- 2026-11-19   Venkata Ramana   Initial version. Added TRY...CATCH, transaction
--                               handling, error logging, standard JSON response
--                               and HTTP status codes.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Guard_Preapproved_Get_Guest_Details_Web]
    @guardtoken VARCHAR(1000),          -- Match the parameter type of fn_ValidateVendorSession
    @ipadd      VARCHAR(100),
    @dinfo      VARCHAR(100)
AS
BEGIN
    -- -----------------------------------------------------------------
    -- Session options
    -- NOCOUNT   : suppresses "rows affected" messages.
    -- XACT_ABORT: rolls back the whole transaction on a run-time error.
    -- -----------------------------------------------------------------
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    -- -----------------------------------------------------------------
    -- Configuration
    -- -----------------------------------------------------------------
    DECLARE @PassPhrase     VARCHAR(100) = 'KTS';   -- Passphrase used to decrypt stored session tokens.
                                                    -- SECURITY: move to a secure store; do not hard-code.
    -- -----------------------------------------------------------------
    -- Response and tracing
    -- @HttpStatus = NULL means "no outcome yet". Every step runs only
    -- while it is still NULL, so the first failure is the one returned.
    -- -----------------------------------------------------------------
    DECLARE @TraceId      UNIQUEIDENTIFIER = NEWID();
    DECLARE @ProcName     NVARCHAR(400)    = QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    DECLARE @HttpStatus   INT              = NULL;     -- HTTP status code of the response
    DECLARE @ErrorCode    VARCHAR(50)      = NULL;     -- Machine-readable error identifier
    DECLARE @ErrorField   VARCHAR(50)      = NULL;     -- Offending input, when applicable
    DECLARE @Message      NVARCHAR(500)    = NULL;     -- Human-readable message
    DECLARE @VisitorsJson NVARCHAR(MAX)    = NULL;     -- Raw response of fn_Get_PreApproved_Visitors_JSON
    DECLARE @ResponseJson NVARCHAR(MAX)    = NULL;     -- Final JSON returned to the caller
    -- -----------------------------------------------------------------
    -- Time (captured once so every step sees the same moment)
    -- -----------------------------------------------------------------
    DECLARE @Now DATETIME = GETDATE();
    -- -----------------------------------------------------------------
    -- IP validation helpers
    -- -----------------------------------------------------------------
    DECLARE @IsValidIp     BIT          = 0;
    DECLARE @ColonCount    INT          = 0;
    DECLARE @DblColonCount INT          = 0;
    DECLARE @V6Left        VARCHAR(100) = NULL;        -- Text before "::"
    DECLARE @V6Right       VARCHAR(100) = NULL;        -- Text after "::"
    DECLARE @V6Pos         INT          = 0;
    -- -----------------------------------------------------------------
    -- Session and guard details
    -- -----------------------------------------------------------------
    DECLARE @FnErrorCode INT          = NULL;          -- Error code returned by the session function
    DECLARE @FnErrorMsg  VARCHAR(200) = NULL;          -- Error message returned by the session function
    DECLARE @VendorId    BIGINT       = 0;
    DECLARE @SocietyId   BIGINT       = 0;
    DECLARE @StaffId     BIGINT       = 0;
    -- -----------------------------------------------------------------
    -- Error capture (used by the CATCH block)
    -- -----------------------------------------------------------------
    DECLARE @ErrNumber  INT            = NULL;
    DECLARE @ErrMessage NVARCHAR(4000) = NULL;
    DECLARE @ErrLine    INT            = NULL;
    BEGIN TRY
        -- =============================================================
        -- Step 1: Normalise the input parameters (trim, NULL to empty)
        -- =============================================================
        SET @guardtoken = LTRIM(RTRIM(ISNULL(@guardtoken, '')));
        SET @ipadd      = LTRIM(RTRIM(ISNULL(@ipadd,      '')));
        SET @dinfo      = LTRIM(RTRIM(ISNULL(@dinfo,      '')));
        -- =============================================================
        -- Step 2: Validate the required parameters (400 Bad Request)
        -- =============================================================
        IF @guardtoken = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'guardtoken';
            SET @Message    = N'Invalid session.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'ipadd';
            SET @Message    = N'Request declined. IP address is required.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'dinfo';
            SET @Message    = N'Request declined. Device information is required.';
        END;
        -- =============================================================
        -- Step 3: Validate the IP address format (400 Bad Request)
        -- IPv4-mapped IPv6 (for example ::ffff:1.2.3.4) is not accepted.
        -- =============================================================
        IF @HttpStatus IS NULL
        BEGIN
            SET @ColonCount = LEN(@ipadd) - LEN(REPLACE(@ipadd, ':', ''));
            -- The longest valid textual IPv6 address is 45 characters.
            IF LEN(@ipadd) <= 45
            BEGIN
                IF @ipadd LIKE '%.%' AND @ColonCount = 0
                BEGIN
                    -- IPv4: exactly 3 dots, digits and dots only, four octets
                    -- of 1-3 digits, each 0-255, no leading zeros. Empty octets
                    -- (for example "1..2.3" or ".1.2.3") are caught by LEN(s.value) = 0.
                    IF (LEN(@ipadd) - LEN(REPLACE(@ipadd, '.', ''))) = 3
                       AND @ipadd NOT LIKE '%[^0-9.]%'
                       AND NOT EXISTS (
                               SELECT 1
                               FROM   STRING_SPLIT(@ipadd, '.') AS s
                               WHERE  LEN(s.value) = 0
                                  OR  LEN(s.value) > 3
                                  OR  TRY_CAST(s.value AS INT) > 255
                                  OR (LEN(s.value) > 1 AND LEFT(s.value, 1) = '0')
                           )
                    BEGIN
                        SET @IsValidIp = 1;
                    END;
                END
                ELSE IF @ColonCount >= 2 AND @ipadd NOT LIKE '%.%'
                BEGIN
                    -- IPv6: hex digits and colons only, no ":::", at most one "::".
                    IF @ipadd NOT LIKE '%[^0-9A-Fa-f:]%'
                       AND @ipadd NOT LIKE '%:::%'
                    BEGIN
                        SET @DblColonCount = (LEN(@ipadd) - LEN(REPLACE(@ipadd, '::', ''))) / 2;
                        IF @DblColonCount = 1
                        BEGIN
                            -- Compressed form: validate the text either side of "::".
                            SET @V6Pos   = CHARINDEX('::', @ipadd);
                            SET @V6Left  = LEFT(@ipadd, @V6Pos - 1);
                            SET @V6Right = SUBSTRING(@ipadd, @V6Pos + 2, LEN(@ipadd));
                            IF @V6Left  NOT LIKE ':%'
                               AND @V6Left  NOT LIKE '%:'
                               AND @V6Right NOT LIKE ':%'
                               AND @V6Right NOT LIKE '%:'
                               AND (
                                      (SELECT COUNT(*) FROM STRING_SPLIT(@V6Left,  ':') AS s WHERE s.value <> '')
                                    + (SELECT COUNT(*) FROM STRING_SPLIT(@V6Right, ':') AS s WHERE s.value <> '')
                                   ) <= 7
                               AND NOT EXISTS (
                                       SELECT 1
                                       FROM   STRING_SPLIT(@V6Left, ':') AS s
                                       WHERE  s.value <> ''
                                         AND (LEN(s.value) > 4 OR s.value LIKE '%[^0-9A-Fa-f]%')
                                   )
                               AND NOT EXISTS (
                                       SELECT 1
                                       FROM   STRING_SPLIT(@V6Right, ':') AS s
                                       WHERE  s.value <> ''
                                         AND (LEN(s.value) > 4 OR s.value LIKE '%[^0-9A-Fa-f]%')
                                   )
                            BEGIN
                                SET @IsValidIp = 1;
                            END;
                        END
                        ELSE IF @DblColonCount = 0
                        BEGIN
                            -- Full form: exactly 8 groups of 1-4 hex characters.
                            IF @ipadd NOT LIKE ':%'
                               AND @ipadd NOT LIKE '%:'
                               AND (SELECT COUNT(*) FROM STRING_SPLIT(@ipadd, ':')) = 8
                               AND NOT EXISTS (
                                       SELECT 1
                                       FROM   STRING_SPLIT(@ipadd, ':') AS s
                                       WHERE  LEN(s.value) = 0
                                          OR  LEN(s.value) > 4
                                          OR  s.value LIKE '%[^0-9A-Fa-f]%'
                                   )
                            BEGIN
                                SET @IsValidIp = 1;
                            END;
                        END;
                        -- @DblColonCount > 1 stays invalid: only one "::" is legal.
                    END;
                END;
            END;
            IF @IsValidIp = 0
            BEGIN
                SET @HttpStatus = 400;
                SET @ErrorCode  = 'INVALID_IP_ADDRESS';
                SET @ErrorField = 'ipadd';
                SET @Message    = N'Request declined. Invalid IP address.';
            END;
        END;
        -- =============================================================
        -- Steps 4 to 6 run inside one transaction
        -- =============================================================
        IF @HttpStatus IS NULL
        BEGIN
            BEGIN TRANSACTION;
            -- ---------------------------------------------------------
            -- Step 4: Validate the guard session (401 / 403)
            -- ---------------------------------------------------------
            SELECT @VendorId    = vs.VendorId,
                   @SocietyId   = vs.SocId,
                   @FnErrorCode = vs.ErrorCode,
                   @FnErrorMsg  = vs.ErrorMsg
            FROM   dbo.fn_ValidateVendorSession(@guardtoken, 'W', @PassPhrase, @Now) AS vs;
            IF ISNULL(@FnErrorCode, 0) <> 200
            BEGIN
                SET @HttpStatus = CASE WHEN @FnErrorCode = 403 THEN 403 ELSE 401 END;
                SET @ErrorCode  = CASE WHEN @HttpStatus  = 403 THEN 'FORBIDDEN' ELSE 'UNAUTHORIZED' END;
                SET @ErrorField = 'guardtoken';
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
            END;
            -- ---------------------------------------------------------
            -- Step 5: Resolve the active guard profile (403 Forbidden)
            -- ---------------------------------------------------------
            IF @HttpStatus IS NULL
            BEGIN
                SELECT TOP (1)
                       @StaffId = sd.staff_id
                FROM   dbo.Niv_Staff_Details AS sd WITH (NOLOCK)
                INNER JOIN dbo.Niv_Vendor    AS nv WITH (NOLOCK)
                        ON nv.vendor_id = sd.vendor_id
                WHERE  sd.vendor_id      = @VendorId
                  AND  sd.soc_id         = @SocietyId
                  AND  sd.staff_type     = 'G'        -- Guard
                  AND  sd.status         = 'A'        -- Active staff
                  AND  nv.contract_status = 'A'       -- Active vendor contract
                ORDER BY sd.staff_id;
                IF @StaffId = 0
                BEGIN
                    SET @HttpStatus = 403;
                    SET @ErrorCode  = 'GUARD_PROFILE_INACTIVE';
                    SET @Message    = N'Guard profile is not in an active state.';
                END;
            END;
            -- ---------------------------------------------------------
            -- Step 6: Fetch the pre-approved visitors of the society
            -- ---------------------------------------------------------
            IF @HttpStatus IS NULL
            BEGIN
                SET @VisitorsJson = dbo.fn_Get_PreApproved_Visitors_Web_JSON(@SocietyId);
                -- The function returns its own envelope. Anything other than
                -- valid JSON with code 200 is treated as an internal failure.
                IF ISJSON(@VisitorsJson) = 0
                   OR ISNULL(JSON_VALUE(@VisitorsJson, '$.code'), '0') <> '200'
                BEGIN
                    SET @HttpStatus = 500;
                    SET @ErrorCode  = 'VISITOR_FETCH_FAILED';
                    SET @Message    = N'Unable to retrieve pre-approved visitors.';
                END
                ELSE
                BEGIN
                    SET @HttpStatus = 200;
                    SET @Message    = JSON_VALUE(@VisitorsJson, '$.message');
                END;
            END;
            COMMIT TRANSACTION;
        END;
        -- =============================================================
        -- Step 7: Build the standard JSON response
        -- =============================================================
        IF @HttpStatus = 200
        BEGIN
            -- Success envelope
            SET @ResponseJson =
            (
                SELECT
                    'success'                                           AS [status],
                    @HttpStatus                                         AS [code],
                    @Message                                            AS [message],
                    JSON_QUERY(@VisitorsJson, '$.data')                 AS [data],
                    @TraceId                                            AS [trace_id],
                    CONVERT(VARCHAR(30), SYSUTCDATETIME(), 126) + 'Z'   AS [timestamp]
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
            );
        END
        ELSE
        BEGIN
            -- Error envelope (validation, authentication and authorisation failures)
            SET @ResponseJson =
            (
                SELECT
                    'error'                                             AS [status],
                    @HttpStatus                                         AS [code],
                    @Message                                            AS [message],
                    NULL                                                AS [data],
                    @ErrorCode                                          AS [error.code],
                    @ErrorField                                         AS [error.field],
                    @TraceId                                            AS [trace_id],
                    CONVERT(VARCHAR(30), SYSUTCDATETIME(), 126) + 'Z'   AS [timestamp]
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
            );
        END;
    END TRY
    BEGIN CATCH
        -- -------------------------------------------------------------
        -- Capture the error details before anything can overwrite them
        -- -------------------------------------------------------------
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        -- Roll back first so the log entry below is not rolled back with it
        IF @@TRANCOUNT > 0
        BEGIN
            ROLLBACK TRANSACTION;
        END;
        -- -------------------------------------------------------------
        -- Write the error to the log table. A failure here must not hide
        -- the original error, so it has its own TRY...CATCH.
        -- -------------------------------------------------------------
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
                @TraceId,
                @ProcName,
                @ErrNumber,
                @ErrMessage,
                @ErrLine,
                GETDATE()
            );
        END TRY
        BEGIN CATCH
            -- Logging failed; nothing more can be done. Continue to the response.
            SET @ErrNumber = @ErrNumber;
        END CATCH;
        -- -------------------------------------------------------------
        -- Return a generic 500 response. Internal details stay in the log
        -- and are linked to the caller's response by trace_id.
        -- -------------------------------------------------------------
        SET @ResponseJson =
        (
            SELECT
                'error'                                             AS [status],
                500                                                 AS [code],
                N'An unexpected error occurred. Please contact support with the trace id.' AS [message],
                NULL                                                AS [data],
                'INTERNAL_SERVER_ERROR'                             AS [error.code],
                NULL                                                AS [error.field],
                @TraceId                                            AS [trace_id],
                CONVERT(VARCHAR(30), SYSUTCDATETIME(), 126) + 'Z'   AS [timestamp]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END CATCH;
    -- -----------------------------------------------------------------
    -- Single exit point: return the JSON response
    -- -----------------------------------------------------------------
    SELECT @ResponseJson AS response;
END;
GO
