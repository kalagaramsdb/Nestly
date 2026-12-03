/****** Object:  StoredProcedure [dbo].[USP_Get_Scheduled_Domestic_Help_PreApprovals_Web]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created:      Venkata Ramana
-- Create date:  2026-11-26
-- Modified:
-- Modified:
-- Description:  Returns the scheduled (status = 'S') domestic-help pre-approvals of the
--               society that the calling guard is mapped to. The caller is authenticated
--               with a guard session token; the society is derived from the session,
--               never supplied by the client.
--
--               Flow:
--                 1. Normalize the input parameters.
--                 2. Validate the required parameters             -> 400
--                 3. Validate the IP address format (IPv4/IPv6)   -> 400
--                 4. Validate the guard session                   -> 401 / 403
--                 5. Resolve the active guard profile             -> 403
--                 6. Fetch the pre-approvals for the society      -> 200 / 500
--                 7. Build the standard JSON response
--               Steps 4 to 6 run inside one transaction. Any unhandled error is rolled
--               back and written to dbo.Niv_Error_Log, and a generic 500 is returned.
--
-- Parameters:   @guardtoken VARCHAR(1000) - Guard session token (required)
--               @ipadd      VARCHAR(100)  - Client IP address, IPv4 or IPv6 (required)
--               @dinfo      VARCHAR(100)  - Client device information (required)
--
-- Returns:      One result set with one column [response] (NVARCHAR(MAX), JSON).
--
--               Success (HTTP 200):
--               {
--                 "status"    : "success",
--                 "code"      : 200,
--                 "message"   : "Scheduled domestic help pre-approvals retrieved successfully.",
--                 "data"      : {
--                   "societyId"    : 33,
--                   "totalCount"   : 1,
--                   "preApprovals" : [ { "preApprovalId": 1, "residentId": 100, ... } ]
--                 },
--                 "traceId"   : "3F2504E0-4F89-11D3-9A0C-0305E82C3301",
--                 "timestamp" : "2026-11-26T10:15:30.1234567Z"
--               }
--
--               Error (HTTP 400 / 401 / 403 / 500):
--               {
--                 "status"    : "error",
--                 "code"      : 401,
--                 "message"   : "Session validation failed.",
--                 "data"      : null,
--                 "error"     : { "code": "UNAUTHORIZED", "field": "guardtoken" },
--                 "traceId"   : "3F2504E0-4F89-11D3-9A0C-0305E82C3301",
--                 "timestamp" : "2026-11-26T10:15:30.1234567Z"
--               }
--
-- HTTP codes:   200 OK                    - Request succeeded (empty list is still 200)
--               400 Bad Request           - Missing parameter or invalid IP address
--               401 Unauthorized          - Invalid or expired guard session
--               403 Forbidden             - Session forbidden or guard profile inactive
--               500 Internal Server Error - Unexpected error or function failure
--
-- Dependencies: dbo.fn_ValidateVendorSession
--               dbo.fn_Get_Scheduled_Domestic_Help_PreApprovals_Web
--               dbo.Niv_Staff_Details, dbo.Niv_Vendor, dbo.Niv_Error_Log
--               Requires compatibility level 130+ (STRING_SPLIT, OPENJSON, FOR JSON).
--
-- Change log:
--   2026-11-26  Venkata Ramana  Initial version.
--                               - Added SET XACT_ABORT ON and XACT_STATE() based rollback.
--                               - Aligned the response parsing with the JSON contract of
--                                 dbo.fn_Get_Scheduled_Domestic_Help_PreApprovals.
--                               - Replaced the stale function name in the log text.
--                               - Replaced the no-op CATCH statement with a flag.
--                               - Standardized the response (camelCase keys, ISO 8601 UTC).
--                               - Renamed "visitors" to "preApprovals" for consistency.
--                               - Logged handled failures with a NULL error_line.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Get_Scheduled_Domestic_Help_PreApprovals_Web]
    @guardtoken VARCHAR(1000),
    @ipadd      VARCHAR(100),
    @dinfo      VARCHAR(100)
AS
BEGIN
    -- NOCOUNT prevents extra result sets from interfering with the SELECT below.
    -- XACT_ABORT guarantees the transaction is doomed (and rolled back) on a runtime error.
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    -- -----------------------------------------------------------------
    -- Configuration
    -- -----------------------------------------------------------------
    DECLARE @PassPhrase VARCHAR(100) = 'KTS';   -- SECURITY: move to a secure store; do not hard-code.
    -- -----------------------------------------------------------------
    -- Response and tracing
    -- -----------------------------------------------------------------
    DECLARE @TraceId         UNIQUEIDENTIFIER = NEWID();
    DECLARE @ProcName        NVARCHAR(400)    = QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    DECLARE @HttpStatus      INT              = NULL;
    DECLARE @ErrorCode       VARCHAR(50)      = NULL;
    DECLARE @ErrorField      VARCHAR(50)      = NULL;
    DECLARE @Message         NVARCHAR(500)    = NULL;
    DECLARE @PreApprovalsJson NVARCHAR(MAX)   = NULL;
    DECLARE @FnStatus        NVARCHAR(50)     = NULL;
    DECLARE @TotalCount      INT              = 0;
    DECLARE @ResponseJson    NVARCHAR(MAX)    = NULL;
    -- Details of a handled failure that must be written to the error log
    -- (set inside the transaction, written after it has been committed).
    DECLARE @LogMessage      NVARCHAR(4000)   = NULL;
    DECLARE @LogWriteFailed  BIT              = 0;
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
        -- Step 1: Normalize the input parameters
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
            SET @Message    = N'Request declined. Guard token is required.';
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
                -- ---------------------------------------------
                -- IPv4: four numeric octets, 0-255, no leading zeros
                -- ---------------------------------------------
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
                -- ---------------------------------------------
                -- IPv6: hexadecimal groups of 1-4 characters
                -- ---------------------------------------------
                ELSE IF @ColonCount >= 2 AND @ipadd NOT LIKE '%.%'
                BEGIN
                    IF @ipadd NOT LIKE '%[^0-9A-Fa-f:]%'
                       AND @ipadd NOT LIKE '%:::%'
                    BEGIN
                        SET @DblColonCount = (LEN(@ipadd) - LEN(REPLACE(@ipadd, '::', ''))) / 2;
                        -- Compressed form (one "::")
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
                        -- Full form (no "::"): exactly eight groups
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
                FROM       dbo.Niv_Staff_Details AS sd WITH (NOLOCK)
                INNER JOIN dbo.Niv_Vendor        AS nv WITH (NOLOCK)
                        ON nv.vendor_id = sd.vendor_id
                WHERE      sd.vendor_id       = @VendorId
                  AND      sd.soc_id          = @SocietyId
                  AND      sd.staff_type      = 'G'     -- Guard
                  AND      sd.status          = 'A'     -- Active staff
                  AND      nv.contract_status = 'A'     -- Active vendor contract
                ORDER BY   sd.staff_id;
                IF @StaffId = 0
                BEGIN
                    SET @HttpStatus = 403;
                    SET @ErrorCode  = 'GUARD_PROFILE_INACTIVE';
                    SET @ErrorField = NULL;
                    SET @Message    = N'Guard profile is not in an active state.';
                END;
            END;
            -- ---------------------------------------------------------
            -- Step 6: Fetch the scheduled pre-approvals of the society
            -- ---------------------------------------------------------
            IF @HttpStatus IS NULL
            BEGIN
                SET @PreApprovalsJson = dbo.fn_Get_Scheduled_Domestic_Help_PreApprovals_Web(@SocietyId);
                -- CASE guarantees JSON_VALUE is only evaluated on valid JSON.
                SET @FnStatus = CASE WHEN ISJSON(@PreApprovalsJson) = 1
                                     THEN JSON_VALUE(@PreApprovalsJson, '$.status')
                                END;
                IF ISNULL(@FnStatus, N'') <> N'success'
                BEGIN
                    SET @HttpStatus = 500;
                    SET @ErrorCode  = 'PRE_APPROVAL_FETCH_FAILED';
                    SET @Message    = N'Unable to retrieve scheduled domestic help pre-approvals.';
                    -- Build the log text now; it is written after COMMIT below.
                    SET @LogMessage =
                          N'fn_Get_Scheduled_Domestic_Help_PreApprovals failed. '
                        + N'society_id='  + ISNULL(CAST(@SocietyId AS NVARCHAR(20)), N'NULL')
                        + N'; vendor_id=' + ISNULL(CAST(@VendorId  AS NVARCHAR(20)), N'NULL')
                        + N'; is_null='   + CASE WHEN @PreApprovalsJson IS NULL THEN N'yes' ELSE N'no' END
                        + N'; isjson='    + ISNULL(CAST(ISJSON(@PreApprovalsJson) AS NVARCHAR(5)), N'NULL')
                        + N'; fn_status=' + ISNULL(@FnStatus, N'NULL')
                        + N'; raw_output=' + ISNULL(LEFT(@PreApprovalsJson, 2000), N'NULL');
                END
                ELSE
                BEGIN
                    SELECT @TotalCount = COUNT(*)
                    FROM   OPENJSON(@PreApprovalsJson, '$.data');
                    SET @HttpStatus = 200;
                    SET @Message    = N'Scheduled domestic help pre-approvals retrieved successfully.';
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
                        50001,          -- Custom code: handled failure, not a SQL Server error
                        @LogMessage,
                        NULL,           -- No line number for a handled failure
                        GETDATE()
                    );
                END TRY
                BEGIN CATCH
                    SET @LogWriteFailed = 1;    -- Logging failed; continue to the response.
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
                    @SocietyId                                          AS [data.societyId],
                    @TotalCount                                         AS [data.totalCount],
                    JSON_QUERY(ISNULL(JSON_QUERY(@PreApprovalsJson, '$.data'), N'[]'))
                                                                        AS [data.preApprovals],
                    @TraceId                                            AS [traceId],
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
                    ISNULL(@HttpStatus, 500)                            AS [code],
                    @Message                                            AS [message],
                    NULL                                                AS [data],
                    @ErrorCode                                          AS [error.code],
                    @ErrorField                                         AS [error.field],
                    @TraceId                                            AS [traceId],
                    CONVERT(VARCHAR(30), SYSUTCDATETIME(), 126) + 'Z'   AS [timestamp]
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
            );
        END;
    END TRY
    BEGIN CATCH
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        -- XACT_STATE() also covers a doomed (uncommittable) transaction.
        IF XACT_STATE() <> 0
        BEGIN
            ROLLBACK TRANSACTION;
        END;
        -- Log after the rollback so the log row itself is never rolled back.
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
            SET @LogWriteFailed = 1;    -- Never let a logging failure hide the response.
        END CATCH;
        SET @ResponseJson =
        (
            SELECT
                'error'                                             AS [status],
                500                                                 AS [code],
                N'An unexpected error occurred. Please contact support with the trace id.'
                                                                    AS [message],
                NULL                                                AS [data],
                'INTERNAL_SERVER_ERROR'                             AS [error.code],
                NULL                                                AS [error.field],
                @TraceId                                            AS [traceId],
                CONVERT(VARCHAR(30), SYSUTCDATETIME(), 126) + 'Z'   AS [timestamp]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END CATCH;
    SELECT @ResponseJson AS response;
END
GO
