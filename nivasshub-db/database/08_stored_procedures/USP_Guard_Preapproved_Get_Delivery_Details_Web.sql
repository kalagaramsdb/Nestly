/****** Object:  StoredProcedure [dbo].[USP_Guard_Preapproved_Get_Delivery_Details_Web]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  2026-11-19
-- Modified by:  Venkata Ramana
-- Modified date: 2026-11-21
-- Description:  Returns the list of pre-approved delivery visitors for the society
--               that the calling security guard belongs to.
--               Processing steps:
--                 1. Trim and validate the input parameters.
--                 2. Validate the IP address (IPv4 and IPv6).
--                 3. Validate the guard session token (vendor session, type 'M').
--                 4. Resolve the active guard profile for the vendor and society.
--                 5. Fetch the pre-approved visitors through
--                    dbo.fn_Get_PreApproved_Visitors_Delivery_JSON.
--                 6. Return a standard JSON response envelope.
--               Any unexpected error is rolled back, written to dbo.Niv_Error_Log
--               and returned as HTTP 500 with a trace id. A failure of the visitor
--               function is also written to dbo.Niv_Error_Log (with the raw function
--               output) and returned as HTTP 500 VISITOR_FETCH_FAILED.
--               Internal error details are never returned to the caller.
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
-- Usage:        EXEC dbo.USP_Guard_Preapproved_Get_Delivery_Details
--                    @guardtoken = '<token>',
--                    @ipadd      = '192.168.1.10',
--                    @dinfo      = 'Android 14 | Pixel 7';
--
-- Finding a logged failure:
--               SELECT * FROM dbo.Niv_Error_Log WHERE trace_id = '<trace_id from response>';
--
-- Change log
-- ---------------------------------------------------------------------------
-- Date         Author           Description
-- ---------------------------------------------------------------------------
-- 2026-11-19   Venkata Ramana   Initial version. Added TRY...CATCH, transaction
--                               handling, error logging, standard JSON response
--                               and HTTP status codes.
-- 2026-11-21   Venkata Ramana   Log VISITOR_FETCH_FAILED to dbo.Niv_Error_Log with
--                               the raw function output. Made the JSON check safe
--                               against invalid JSON. Fixed header references.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Guard_Preapproved_Get_Delivery_Details_Web]
    @guardtoken VARCHAR(1000),          -- Match the parameter type of fn_ValidateVendorSession
    @ipadd      VARCHAR(100),
    @dinfo      VARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    -- -----------------------------------------------------------------
    -- Configuration
    -- -----------------------------------------------------------------
    DECLARE @PassPhrase     VARCHAR(100) = 'KTS';   -- SECURITY: move to a secure store; do not hard-code.
    -- -----------------------------------------------------------------
    -- Response and tracing
    -- -----------------------------------------------------------------
    DECLARE @TraceId      UNIQUEIDENTIFIER = NEWID();
    DECLARE @ProcName     NVARCHAR(400)    = QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    DECLARE @HttpStatus   INT              = NULL;
    DECLARE @ErrorCode    VARCHAR(50)      = NULL;
    DECLARE @ErrorField   VARCHAR(50)      = NULL;
    DECLARE @Message      NVARCHAR(500)    = NULL;
    DECLARE @VisitorsJson NVARCHAR(MAX)    = NULL;
    DECLARE @ResponseJson NVARCHAR(MAX)    = NULL;
    -- Details of a handled failure that must be written to the error log
    -- (set inside the transaction, written after it has been committed).
    DECLARE @LogMessage   NVARCHAR(4000)   = NULL;
    -- -----------------------------------------------------------------
    -- Time
    -- -----------------------------------------------------------------
    DECLARE @Now DATETIME = GETDATE();
    -- -----------------------------------------------------------------
    -- IP validation helpers
    -- -----------------------------------------------------------------
    DECLARE @IsValidIp     BIT          = 0;
    DECLARE @ColonCount    INT          = 0;
    DECLARE @DblColonCount INT          = 0;
    DECLARE @V6Left        VARCHAR(100) = NULL;
    DECLARE @V6Right       VARCHAR(100) = NULL;
    DECLARE @V6Pos         INT          = 0;
    -- -----------------------------------------------------------------
    -- Session and guard details
    -- -----------------------------------------------------------------
    DECLARE @FnErrorCode INT          = NULL;
    DECLARE @FnErrorMsg  VARCHAR(200) = NULL;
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
        -- Step 1: Normalise the input parameters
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
            IF LEN(@ipadd) <= 45
            BEGIN
                IF @ipadd LIKE '%.%' AND @ColonCount = 0
                BEGIN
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
                    IF @ipadd NOT LIKE '%[^0-9A-Fa-f:]%'
                       AND @ipadd NOT LIKE '%:::%'
                    BEGIN
                        SET @DblColonCount = (LEN(@ipadd) - LEN(REPLACE(@ipadd, '::', ''))) / 2;
                        IF @DblColonCount = 1
                        BEGIN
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
                SET @VisitorsJson = dbo.fn_Get_PreApproved_Visitors_Delivery_JSON_Web(@SocietyId);
                -- CASE guarantees JSON_VALUE is only evaluated on valid JSON.
                IF ISNULL(ISJSON(@VisitorsJson), 0) = 0
                   OR ISNULL(CASE WHEN ISJSON(@VisitorsJson) = 1
                                  THEN JSON_VALUE(@VisitorsJson, '$.statusCode') END, '0') <> '200'
                BEGIN
                    SET @HttpStatus = 500;
                    SET @ErrorCode  = 'VISITOR_FETCH_FAILED';
                    SET @Message    = N'Unable to retrieve pre-approved visitors.';
                    -- Build the log text now; it is written after COMMIT below.
                    SET @LogMessage =
                          N'fn_Get_PreApproved_Visitors_Delivery_JSON failed. '
                        + N'society_id=' + ISNULL(CAST(@SocietyId AS NVARCHAR(20)), N'NULL')
                        + N'; vendor_id=' + ISNULL(CAST(@VendorId AS NVARCHAR(20)), N'NULL')
                        + N'; is_null=' + CASE WHEN @VisitorsJson IS NULL THEN N'yes' ELSE N'no' END
                        + N'; isjson=' + ISNULL(CAST(ISJSON(@VisitorsJson) AS NVARCHAR(5)), N'NULL')
                        + N'; statusCode=' + ISNULL(CASE WHEN ISJSON(@VisitorsJson) = 1
                                                         THEN JSON_VALUE(@VisitorsJson, '$.statusCode') END, N'NULL')
                        + N'; function_message=' + ISNULL(CASE WHEN ISJSON(@VisitorsJson) = 1
                                                               THEN JSON_VALUE(@VisitorsJson, '$.message') END, N'NULL')
                        + N'; raw_output=' + ISNULL(LEFT(@VisitorsJson, 2000), N'NULL');
                END
                ELSE
                BEGIN
                    SET @HttpStatus = 200;
                    SET @Message    = JSON_VALUE(@VisitorsJson, '$.message');
                END;
            END;
            COMMIT TRANSACTION;
            -- ---------------------------------------------------------
            -- Write the handled failure to the error log (after the commit,
            -- so it can never be rolled back). A logging failure must not
            -- change the response, so it has its own TRY...CATCH.
            -- ---------------------------------------------------------
            IF @LogMessage IS NOT NULL
            BEGIN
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
                        50001,                  -- Custom code: handled failure, not a SQL Server error
                        @LogMessage,
                        0,
                        GETDATE()
                    );
                END TRY
                BEGIN CATCH
                    SET @ErrNumber = ERROR_NUMBER();   -- Logging failed; continue to the response.
                END CATCH;
            END;
        END;
        -- =============================================================
        -- Step 7: Build the standard JSON response
        -- =============================================================
        IF @HttpStatus = 200
        BEGIN
            SET @ResponseJson =
            (
                SELECT
                    'success'                                           AS [status],
                    @HttpStatus                                         AS [code],
                    @Message                                            AS [message],
                    @SocietyId                                          AS [data.society_id],
                    ISNULL(TRY_CAST(JSON_VALUE(@VisitorsJson, '$.totalRecords') AS INT), 0)
                                                                        AS [data.total_count],
                    JSON_QUERY(@VisitorsJson, '$.data')                 AS [data.visitors],
                    @TraceId                                            AS [trace_id],
                    CONVERT(VARCHAR(30), SYSUTCDATETIME(), 126) + 'Z'   AS [timestamp]
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
            );
        END
        ELSE
        BEGIN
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
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        IF @@TRANCOUNT > 0
        BEGIN
            ROLLBACK TRANSACTION;
        END;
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
            SET @ErrNumber = @ErrNumber;
        END CATCH;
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
    SELECT @ResponseJson AS response;
END;
GO
