/****** Object:  StoredProcedure [dbo].[USP_Vendor_Get_Guard_Duty_Details]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:        Venkata Ramana
-- Created By:    Venkata Ramana
-- Create Date:   01-Nov-2026
-- Modified By:   Venkata Ramana
-- Modified Date: 01-Nov-2026
-- Description:   Returns the guard duty roster for every active guard (staff
--                member) of the logged-in vendor, as a single JSON response.
--
--                Flow:
--                  1. Validate and trim the inputs (session token, IP, device).
--                  2. Validate the vendor session (fn_ValidateVendorSession).
--                  3. Confirm the vendor's society is active.
--                  4. Collect the duty roster of all active guards of the vendor
--                     (fn_GetStaffDutyDetails) into one flat array.
--                  5. Rotate the refresh token and extend the session expiry,
--                     inside a transaction.
--                  6. Return a standard JSON envelope.
--
--                On an unexpected error the transaction is rolled back, the error
--                is written to Niv_Error_Log, and a generic HTTP 500 response
--                carrying the trace id is returned. Internal error details are
--                never exposed to the caller.
--
--                Normalization (BCNF): the procedure stores nothing itself. Each
--                fact is read from the table that owns it: sessions from
--                NIV_Vendor_Sessions, society from Niv_Society_Registrations,
--                guards from Niv_Staff_Details, and duties from
--                fn_GetStaffDutyDetails.
--
-- Parameters:    @session_token  VARCHAR(MAX)  - Vendor session token
--                @dinfo          VARCHAR(100)  - Device information
--                @ipadd          VARCHAR(100)  - Client IP address (IPv4 or IPv6)
--
-- Returns:       One row, one column [Response] (NVARCHAR(MAX), JSON):
--                {
--                  "success":    true | false,
--                  "statusCode": 200 | 400 | 401 | 403 | 500,
--                  "message":    "<text>",
--                  "data": {
--                    "refreshToken": "<token>",
--                    "expiresOn":    "<ISO 8601, server time>",
--                    "duties":       [ <objects from fn_GetStaffDutyDetails> ]
--                  },
--                  "error": { "code": "<MACHINE_CODE>", "field": "<input|null>" },
--                  "traceId":   "<GUID>",
--                  "timestamp": "<ISO 8601, UTC>"
--                }
--                "data" is null on failure. "error" is null on success.
--
-- HTTP Codes:    200 OK            - Duty details returned
--                400 Bad Request   - Missing or invalid input
--                401 Unauthorized  - Session invalid, expired or not found
--                403 Forbidden     - Vendor not permitted or society inactive
--                500 Server Error  - Unexpected error (logged in Niv_Error_Log)
--
-- Tables Used:   NIV_Vendor_Sessions, Niv_Society_Registrations,
--                Niv_Staff_Details, Niv_Error_Log
--
-- Functions:     fn_ValidateVendorSession, fn_GetStaffDutyDetails
--
-- Usage:         EXEC dbo.USP_Vendor_Get_Guard_Duty_Details
--                     @session_token = '<token>',
--                     @dinfo         = 'Android 14 / Pixel 8',
--                     @ipadd         = '192.168.1.10';
--
-- Requires:      SQL Server 2017 or later (STRING_AGG, STRING_SPLIT, CREATE OR ALTER)
--
-- Change Log
-- ---------------------------------------------------------------------------
-- Date         Modified By      Description
-- ---------------------------------------------------------------------------
-- 01-Nov-2026  Venkata Ramana   Initial version.
--                               - Fixed fn_GetStaffDutyDetails call (a subquery
--                                 cannot be passed as a function argument, and a
--                                 vendor has many guards). Duties are now
--                                 aggregated across all active guards.
--                               - Removed the template SELECT placeholder.
--                               - Added BEGIN TRAN / COMMIT, so the existing
--                                 ROLLBACK TRAN now has a transaction to roll back.
--                               - Added TRY/CATCH with logging to Niv_Error_Log.
--                               - Added SET XACT_ABORT ON.
--                               - Removed NOLOCK hints (dirty reads).
--                               - Replaced the response with a standard JSON
--                                 envelope and correct HTTP status codes.
--                               - Returned the rotated refresh token to the caller.
--                               - Renumbered steps and corrected indentation.
-- ---------------------------------------------------------------------------
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Vendor_Get_Guard_Duty_Details]
    @session_token VARCHAR(MAX),
    @dinfo         VARCHAR(100),
    @ipadd         VARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;       -- Prevent extra result sets from interfering with the response
    SET XACT_ABORT ON;    -- Any run-time error dooms the transaction, so CATCH can roll back cleanly
    ---------------------------------------------------------------------------
    -- Configuration
    -- NOTE: Move the passphrase to a secure store (key vault or certificate)
    --       instead of keeping it in source code.
    ---------------------------------------------------------------------------
    DECLARE @PassPhrase   VARCHAR(100) = 'KTS';   -- Passphrase for token encryption
    DECLARE @SessionDays  INT          = 10;      -- Session validity in days
    ---------------------------------------------------------------------------
    -- Time (captured once so every step sees the same moment)
    -- NOTE: GETDATE() is kept for consistency with existing columns; prefer
    --       SYSUTCDATETIME() for new tables.
    ---------------------------------------------------------------------------
    DECLARE @Now        DATETIME = GETDATE();
    DECLARE @ExpiresOn  DATETIME = DATEADD(DAY, @SessionDays, @Now);
    ---------------------------------------------------------------------------
    -- Response / tracing
    -- @HttpStatus = NULL means "no outcome yet"; every step runs only while it
    -- is still NULL, so the first failure is the one returned.
    ---------------------------------------------------------------------------
    DECLARE @TraceId       UNIQUEIDENTIFIER = NEWID();
    DECLARE @ProcName      NVARCHAR(400)    = QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID)) + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    DECLARE @HttpStatus    INT              = NULL;
    DECLARE @ErrorCode     VARCHAR(50)      = NULL;   -- Machine-readable error identifier
    DECLARE @ErrorField    VARCHAR(50)      = NULL;   -- Offending input, when applicable
    DECLARE @Message       NVARCHAR(500)    = NULL;   -- Human-readable message
    DECLARE @DutiesJson    NVARCHAR(MAX)    = NULL;   -- Flat duty array
    DECLARE @DataJson      NVARCHAR(MAX)    = NULL;   -- "data" node of the response
    DECLARE @ErrorJson     NVARCHAR(MAX)    = NULL;   -- "error" node of the response
    DECLARE @ResponseJson  NVARCHAR(MAX)    = NULL;   -- Final response
    ---------------------------------------------------------------------------
    -- Error capture (CATCH block)
    ---------------------------------------------------------------------------
    DECLARE @ErrNumber   INT            = NULL;
    DECLARE @ErrMessage  NVARCHAR(4000) = NULL;
    DECLARE @ErrLine     INT            = NULL;
    ---------------------------------------------------------------------------
    -- IP validation helpers
    ---------------------------------------------------------------------------
    DECLARE @IsValidIp      BIT          = 0;
    DECLARE @ColonCount     INT          = 0;
    DECLARE @DblColonCount  INT          = 0;
    DECLARE @V6Left         VARCHAR(100) = NULL;
    DECLARE @V6Right        VARCHAR(100) = NULL;
    DECLARE @V6Pos          INT          = 0;
    ---------------------------------------------------------------------------
    -- Session / vendor working variables
    ---------------------------------------------------------------------------
    DECLARE @FnErrorCode           INT            = NULL;
    DECLARE @FnErrorMsg            VARCHAR(200)   = NULL;
    DECLARE @VendorId              BIGINT         = 0;
    DECLARE @SocietyId             BIGINT         = 0;
    DECLARE @RowsAffected          INT            = 0;
    DECLARE @PlainRefreshToken     VARCHAR(500)   = NULL;
    DECLARE @EncryptedRefreshToken VARBINARY(MAX) = NULL;
    BEGIN TRY
        -----------------------------------------------------------------------
        -- Step 1: Trim and validate the inputs
        -----------------------------------------------------------------------
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        IF @session_token = ''
        BEGIN
            SET @HttpStatus = 400;
            SET @ErrorCode  = 'VALIDATION_ERROR';
            SET @ErrorField = 'session_token';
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
        -----------------------------------------------------------------------
        -- Step 2: Validate the IP address format (IPv4 or IPv6)
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SET @ColonCount = LEN(@ipadd) - LEN(REPLACE(@ipadd, ':', ''));
            -- The longest valid textual IPv6 address is 45 characters.
            IF LEN(@ipadd) <= 45
            BEGIN
                IF @ipadd LIKE '%.%' AND @ColonCount = 0
                BEGIN
                    -- IPv4: exactly 3 dots, digits and dots only, four octets of
                    -- 1-3 digits, each 0-255, no leading zeros. Empty octets
                    -- (e.g. "1..2.3" or ".1.2.3") are caught by LEN(s.value) = 0.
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
                    END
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
                            END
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
                            END
                        END
                        -- @DblColonCount > 1 stays invalid: only one "::" is legal.
                    END
                END
            END
            IF @IsValidIp = 0
            BEGIN
                SET @HttpStatus = 400;
                SET @ErrorCode  = 'INVALID_IP_ADDRESS';
                SET @ErrorField = 'ipadd';
                SET @Message    = N'Request declined. Invalid IP address.';
            END
        END;
        -----------------------------------------------------------------------
        -- Step 3: Validate the vendor session
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT @VendorId    = v.VendorId,
                   @SocietyId   = v.SocId,
                   @FnErrorCode = v.ErrorCode,
                   @FnErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateVendorSession(@session_token, 'M', @PassPhrase, @Now) AS v;
            IF ISNULL(@FnErrorCode, 0) <> 200
            BEGIN
                SET @HttpStatus = CASE WHEN @FnErrorCode = 403 THEN 403 ELSE 401 END;
                SET @ErrorCode  = CASE WHEN @HttpStatus  = 403 THEN 'FORBIDDEN' ELSE 'UNAUTHORIZED' END;
                SET @ErrorField = 'session_token';
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
            END
        END;
        -----------------------------------------------------------------------
        -- Step 4: Confirm the society is active
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
           AND NOT EXISTS (
                   SELECT 1
                   FROM   dbo.Niv_Society_Registrations
                   WHERE  soc_id   = @SocietyId
                     AND  isactive = 'A'
               )
        BEGIN
            SET @HttpStatus = 403;
            SET @ErrorCode  = 'INVALID_SOCIETY_DETAILS';
            SET @ErrorField = NULL;
            SET @Message    = N'Invalid society.';
        END;
        -----------------------------------------------------------------------
        -- Step 5: Collect the duty roster of all active guards of the vendor
        --         fn_GetStaffDutyDetails returns a JSON array per guard. The
        --         outer brackets are stripped and the pieces are joined into
        --         one flat array. Guards with no duties ("[]") are skipped.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            SELECT @DutiesJson = N'[' + STRING_AGG(SUBSTRING(d.DutyJson, 2, LEN(d.DutyJson) - 2), N',')
                                        WITHIN GROUP (ORDER BY d.StaffId) + N']'
            FROM   (
                       SELECT sd.staff_id                                AS StaffId,
                              dbo.fn_GetStaffDutyDetails(sd.staff_id)    AS DutyJson
                       FROM   dbo.Niv_Staff_Details AS sd
                       WHERE  sd.vendor_id = @VendorId
                         AND  sd.status    = 'A'
                   ) AS d
            WHERE  d.DutyJson <> N'[]';
            SET @DutiesJson = ISNULL(@DutiesJson, N'[]');   -- No guards or duties: empty array
        END;
        -----------------------------------------------------------------------
        -- Step 6: Rotate the refresh token and extend the session
        --         Runs inside a transaction so the session is either fully
        --         updated or left unchanged.
        -----------------------------------------------------------------------
        IF @HttpStatus IS NULL
        BEGIN
            BEGIN TRAN;
            SET @PlainRefreshToken     = CONCAT(@VendorId, '_refresh_', CONVERT(VARCHAR(64), CRYPT_GEN_RANDOM(32), 2));
            SET @EncryptedRefreshToken = EncryptByPassPhrase(@PassPhrase, @PlainRefreshToken);
            SET @ExpiresOn             = DATEADD(DAY, @SessionDays, @Now);
            UPDATE dbo.NIV_Vendor_Sessions WITH (ROWLOCK)
            SET    refresh_token   = @EncryptedRefreshToken,
                   device_info     = @dinfo,
                   ipaddress       = @ipadd,
                   lastactivity_On = @Now,
                   expires_on      = @ExpiresOn
            WHERE  Vendorid = @VendorId
              AND  soc_id   = @SocietyId
              AND  isactive = 'A';
            SET @RowsAffected = @@ROWCOUNT;   -- Capture immediately after the UPDATE
            IF @RowsAffected = 0
            BEGIN
                -- No active session to update: nothing was changed.
                ROLLBACK TRAN;
                SET @HttpStatus = 401;
                SET @ErrorCode  = 'SESSION_NOT_FOUND';
                SET @ErrorField = 'session_token';
                SET @Message    = N'Session not found. Please log in again.';
            END
            ELSE
            BEGIN
                COMMIT TRAN;
                SET @HttpStatus = 200;
                SET @Message    = N'Guard duty details retrieved successfully.';
                SET @DataJson =
                (
                    SELECT @PlainRefreshToken                       AS [refreshToken],
                           CONVERT(VARCHAR(30), @ExpiresOn, 126)    AS [expiresOn],
                           JSON_QUERY(@DutiesJson)                  AS [duties]
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                );
            END
        END;
    END TRY
    BEGIN CATCH
        -----------------------------------------------------------------------
        -- Unexpected error: capture, roll back, log, and return a generic 500
        -----------------------------------------------------------------------
        SET @ErrNumber  = ERROR_NUMBER();
        SET @ErrMessage = ERROR_MESSAGE();
        SET @ErrLine    = ERROR_LINE();
        IF XACT_STATE() <> 0
        BEGIN
            ROLLBACK TRAN;   -- Must happen before logging so the log row is not rolled back
        END;
        -- Logging must never hide the original error, so it has its own TRY/CATCH.
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@TraceId, @ProcName, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            SET @ErrNumber = ERROR_NUMBER();   -- Logging failed; response is still returned
        END CATCH;
        SET @HttpStatus = 500;
        SET @ErrorCode  = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField = NULL;
        SET @Message    = N'An unexpected error occurred. Please contact support and quote the trace id.';
        SET @DataJson   = NULL;
    END CATCH;
    ---------------------------------------------------------------------------
    -- Step 7: Build and return the standard JSON response
    ---------------------------------------------------------------------------
    IF @HttpStatus >= 400
    BEGIN
        SET @ErrorJson =
        (
            SELECT @ErrorCode  AS [code],
                   @ErrorField AS [field]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END;
    SET @ResponseJson =
    (
        SELECT CAST(CASE WHEN @HttpStatus = 200 THEN 1 ELSE 0 END AS BIT)  AS [success],
               @HttpStatus                                                  AS [statusCode],
               @Message                                                     AS [message],
               JSON_QUERY(@DataJson)                                        AS [data],
               JSON_QUERY(@ErrorJson)                                       AS [error],
               CONVERT(VARCHAR(36), @TraceId)                               AS [traceId],
               CONVERT(VARCHAR(33), SYSUTCDATETIME(), 127)                  AS [timestamp]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    SELECT @ResponseJson AS [Response];
END;
GO
