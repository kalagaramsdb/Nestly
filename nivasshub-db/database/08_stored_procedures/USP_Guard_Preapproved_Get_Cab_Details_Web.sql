/****** Object:  StoredProcedure [dbo].[USP_Guard_Preapproved_Get_Cab_Details_Web]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created By:   Venkata Ramana
-- Create Date:  2026-11-20
-- Modified By:  Venkata Ramana
-- Modified On:  2026-11-20
-- Description:  Returns the pending pre-approved cab visitors of the
--               society that the calling guard belongs to, as a
--               standard JSON response envelope.
--
--               Processing steps (the first failure is the one returned):
--                 1. Trim and sanitize the input parameters.
--                 2. Validate the required parameters       -> 400
--                 3. Validate the IP address (IPv4 / IPv6)  -> 400
--                 4. Validate the guard session token       -> 401 / 403
--                 5. Resolve the active guard profile       -> 403
--                 6. Fetch pre-approved cab visitors        -> 200 / 500
--                    (dbo.fn_Get_PreApproved_Visitors_Cabs_JSON)
--                 7. Build the final JSON response.
--
--               Steps 4 to 6 run inside one transaction. Any unexpected
--               error rolls back, is written to dbo.Niv_Error_Log and is
--               returned as a generic 500 with a traceId for support.
--
-- Parameters:
--   @guardtoken  VARCHAR(1000) - Encrypted guard session token.
--   @ipadd       VARCHAR(100)  - Client IP address (IPv4 or IPv6).
--   @dinfo       VARCHAR(100)  - Client device information.
--
-- Returns:      Single row, single column "response" (NVARCHAR(MAX)) with:
--               {
--                 "success"      : true | false,
--                 "statusCode"   : 200 | 400 | 401 | 403 | 500,
--                 "message"      : "<human readable message>",
--                 "traceId"      : "<GUID, correlates with Niv_Error_Log>",
--                 "data"         : [ ... ] | null,
--                 "error"        : { "code": "...", "field": "..." } | null,
--                 "timestampUtc" : "<ISO-8601 UTC datetime>"
--               }
--
-- Usage:        EXEC dbo.USP_Guard_Preapproved_Get_Cab_Details
--                    @guardtoken = '<token>',
--                    @ipadd      = '192.168.1.10',
--                    @dinfo      = 'Android 14 / Pixel 7';
--
-- Change Log
-- ---------------------------------------------------------------------
-- Date        | Modified By    | Description
-- ---------------------------------------------------------------------
-- 2026-11-20  | Venkata Ramana | Initial version.
-- 2026-11-20  | Venkata Ramana | Added TRY/CATCH, transaction handling,
--             |                | Niv_Error_Log logging, standard JSON
--             |                | response and HTTP status codes. Fixed
--             |                | function envelope check ($.statusCode).
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Guard_Preapproved_Get_Cab_Details_Web]
    @guardtoken VARCHAR(1000),      -- Must match the parameter type of fn_ValidateVendorSession
    @ipadd      VARCHAR(100),
    @dinfo      VARCHAR(100)
AS
BEGIN
    -- Prevent extra result sets from interfering with the SELECT below,
    -- and roll back automatically on run-time errors.
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    /* -----------------------------------------------------------------
       Constants
       ----------------------------------------------------------------- */
    -- SECURITY: move the passphrase to a secure store; do not hard-code.
    DECLARE @PassPhrase VARCHAR(100) = 'KTS';   -- Passphrase used to decrypt stored session tokens
    /* -----------------------------------------------------------------
       Response and tracing
       @HttpStatus = NULL means "no outcome yet". Every step runs only
       while it is still NULL, so the first failure is the one returned.
       ----------------------------------------------------------------- */
    DECLARE @TraceId      UNIQUEIDENTIFIER = NEWID();
    DECLARE @ProcName     NVARCHAR(400)    = QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    DECLARE @HttpStatus   INT              = NULL;      -- HTTP status code of the response
    DECLARE @IsSuccess    BIT              = 0;         -- Success flag
    DECLARE @ErrorCode    VARCHAR(50)      = NULL;      -- Machine-readable error identifier
    DECLARE @ErrorField   VARCHAR(50)      = NULL;      -- Offending input, when applicable
    DECLARE @Message      NVARCHAR(500)    = NULL;      -- Human-readable message
    DECLARE @VisitorsJson NVARCHAR(MAX)    = NULL;      -- Raw response of fn_Get_PreApproved_Visitors_Cabs_JSON
    DECLARE @DataJson     NVARCHAR(MAX)    = NULL;      -- "data" array returned to the caller
    DECLARE @ErrorJson    NVARCHAR(MAX)    = NULL;      -- "error" object returned to the caller
    DECLARE @ResponseJson NVARCHAR(MAX)    = NULL;      -- Final JSON returned to the caller
    /* -----------------------------------------------------------------
       Time (captured once so every step sees the same moment)
       ----------------------------------------------------------------- */
    DECLARE @Now DATETIME = GETDATE();
    /* -----------------------------------------------------------------
       IP validation helpers
       ----------------------------------------------------------------- */
    DECLARE @IsValidIp     BIT          = 0;
    DECLARE @ColonCount    INT          = 0;
    DECLARE @DblColonCount INT          = 0;
    DECLARE @V6Left        VARCHAR(100) = NULL;         -- Text before "::"
    DECLARE @V6Right       VARCHAR(100) = NULL;         -- Text after "::"
    DECLARE @V6Pos         INT          = 0;
    /* -----------------------------------------------------------------
       Session and guard details
       ----------------------------------------------------------------- */
    DECLARE @FnErrorCode INT          = NULL;           -- Error code returned by the session function
    DECLARE @FnErrorMsg  VARCHAR(200) = NULL;           -- Error message returned by the session function
    DECLARE @VendorId    BIGINT       = 0;
    DECLARE @SocietyId   BIGINT       = 0;
    DECLARE @StaffId     BIGINT       = 0;
    /* -----------------------------------------------------------------
       Error capture (used by the CATCH block)
       ----------------------------------------------------------------- */
    DECLARE @ErrNumber  INT            = NULL;
    DECLARE @ErrMessage NVARCHAR(4000) = NULL;
    DECLARE @ErrLine    INT            = NULL;
    BEGIN TRY
        -- =============================================================
        -- Step 1: Trim and sanitize the input parameters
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
                WHERE  sd.vendor_id       = @VendorId
                  AND  sd.soc_id          = @SocietyId
                  AND  sd.staff_type      = 'G'       -- Guard
                  AND  sd.status          = 'A'       -- Active staff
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
            -- Step 6: Fetch the pre-approved cab visitors of the society
            -- ---------------------------------------------------------
            IF @HttpStatus IS NULL
            BEGIN
                SET @VisitorsJson = dbo.fn_Get_PreApproved_Visitors_Cabs_JSON(@SocietyId);
                -- The function returns its own envelope. Anything other than
                -- valid JSON with statusCode 200 is treated as an internal failure.
                IF ISJSON(@VisitorsJson) = 0
                   OR ISNULL(JSON_VALUE(@VisitorsJson, '$.statusCode'), '0') <> '200'
                BEGIN
                    SET @HttpStatus = 500;
                    SET @ErrorCode  = 'VISITOR_FETCH_FAILED';
                    SET @Message    = N'Unable to retrieve pre-approved visitors.';
                END
                ELSE
                BEGIN
                    SET @HttpStatus = 200;
                    SET @Message    = JSON_VALUE(@VisitorsJson, '$.message');
                    SET @DataJson   = JSON_QUERY(@VisitorsJson, '$.data');
                END;
            END;
            COMMIT TRANSACTION;
        END;
    END TRY
    BEGIN CATCH
        -- Capture the error details before anything can overwrite them.
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        -- Roll back any open transaction (the log insert below must persist).
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        -- Log the error. A failure here must never hide the original error.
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
            -- Intentionally empty: logging is best effort.
            SET @ErrNumber = @ErrNumber;
        END CATCH;
        -- Return a generic message; internal details stay in the log.
        SET @HttpStatus = 500;
        SET @ErrorCode  = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField = NULL;
        SET @Message    = N'An unexpected error occurred. Please contact support with the traceId.';
        SET @DataJson   = NULL;
    END CATCH;
    -- =================================================================
    -- Step 7: Build the standard JSON response
    -- =================================================================
    SET @IsSuccess = CASE WHEN @HttpStatus BETWEEN 200 AND 299 THEN 1 ELSE 0 END;
    IF @IsSuccess = 0
    BEGIN
        SET @ErrorJson =
        (
            SELECT @ErrorCode  AS code,
                   @ErrorField AS field
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END;
    SET @ResponseJson =
    (
        SELECT @IsSuccess            AS success,
               @HttpStatus           AS statusCode,
               @Message              AS message,
               @TraceId              AS traceId,
               JSON_QUERY(@DataJson)  AS data,          -- embeds the array as JSON, not escaped text
               JSON_QUERY(@ErrorJson) AS error,
               SYSUTCDATETIME()      AS timestampUtc
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS response;
END
GO
