/****** Object:  StoredProcedure [dbo].[usp_Get_Society_Vendor_Staff]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created:     Venkata Ramana
-- Create date: 2026-11-12
-- Modified:
-- Modified:
-- Description: Returns society and vendor-staff (guard) details as a single
--              JSON response.
--                * Admin 21 (super admin): the list of all societies
--                  (id and name) plus the vendor staff.
--                * Any other admin: only the vendor staff of the society
--                  passed in @soc_id.
--              Phone numbers and society names are decrypted in this
--              procedure. Errors are written to dbo.Niv_Error_Log, and a
--              generic message is returned to the caller.
--
-- Parameters:  @admin_id  INT  - Id of the calling admin (required)
--              @soc_id    INT  - Society id (required for non-21 admins;
--                                optional for admin 21; NULL = all societies)
--
-- Returns:     Single-row, single-column JSON (nvarchar(max)).
--
--   Success (HTTP 200)
--   {
--     "status": "success", "statusCode": 200, "message": "...",
--     "traceId": "GUID", "timestamp": "ISO-8601 UTC",
--     "data": {
--       "societies":   [ { "societyId": 1, "societyName": "..." } ],   -- admin 21 only
--       "vendorStaff": [ { "vendorId": 1, "societyId": 1, "vendorName": "...",
--                          "mobileNumber": "+91...", "contractStart": "...",
--                          "contractEnd": "...", "staffId": 1,
--                          "employeeType": "Guard", "employeeCode": "..." } ]
--     }
--   }
--
--   Error (HTTP 400 / 404 / 500)
--   {
--     "status": "error", "statusCode": 400, "message": "...",
--     "traceId": "GUID", "timestamp": "ISO-8601 UTC",
--     "error": { "code": "BAD_REQUEST" }
--   }
--
-- HTTP codes:  200 OK | 400 Bad Request | 404 Not Found | 500 Internal Server Error
--
-- Change log
-- ---------------------------------------------------------------------------
-- Date        Author            Description
-- ----------  ----------------  ---------------------------------------------
-- 2026-11-12  Venkata Ramana    Initial version
-- =============================================
CREATE   PROCEDURE [dbo].[usp_Get_Society_Vendor_Staff]
(
    @admin_id INT,
    @soc_id   INT = NULL
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;   -- Any runtime error dooms the transaction and jumps to CATCH
    ------------------------------------------------------------------
    -- Variables and constants
    ------------------------------------------------------------------
    DECLARE @super_admin_id   INT              = 21;
    DECLARE @trace_id         UNIQUEIDENTIFIER = NEWID();
    DECLARE @timestamp        VARCHAR(30)      = CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127) + 'Z';
    DECLARE @status_code      INT              = 200;
    DECLARE @message          NVARCHAR(200)    = N'Request completed successfully.';
    DECLARE @error_code       VARCHAR(50)      = NULL;
    DECLARE @societies_json   NVARCHAR(MAX)    = NULL;
    DECLARE @vendor_staff_json NVARCHAR(MAX)   = NULL;
    -- Error details captured in CATCH
    DECLARE @err_number       INT;
    DECLARE @err_message      NVARCHAR(4000);
    DECLARE @err_line         INT;
    BEGIN TRY
        ------------------------------------------------------------------
        -- 1. Input validation (before any transaction is opened)
        ------------------------------------------------------------------
        IF @admin_id IS NULL OR @admin_id <= 0
        BEGIN
            SELECT @status_code = 400,
                   @message     = N'A valid admin id is required.',
                   @error_code  = 'BAD_REQUEST';
        END
        ELSE IF @admin_id <> @super_admin_id AND (@soc_id IS NULL OR @soc_id <= 0)
        BEGIN
            -- Non-super admins must always provide a society.
            SELECT @status_code = 400,
                   @message     = N'A valid society id is required.',
                   @error_code  = 'BAD_REQUEST';
        END
        ELSE IF @soc_id IS NOT NULL
             AND NOT EXISTS (SELECT 1
                             FROM   dbo.Niv_Society_Registrations WITH (NOLOCK)
                             WHERE  soc_id = @soc_id and isactive = 'A')
        BEGIN
            SELECT @status_code = 404,
                   @message     = N'Society not found.',
                   @error_code  = 'NOT_FOUND';
        END
        -- Return the error envelope and stop if validation failed
        IF @status_code <> 200
        BEGIN
            SELECT  'error'       AS [status],
                    @status_code  AS [statusCode],
                    @message      AS [message],
                    @trace_id     AS [traceId],
                    @timestamp    AS [timestamp],
                    @error_code   AS [error.code]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
            RETURN;
        END
        ------------------------------------------------------------------
        -- 2. Fetch data
        ------------------------------------------------------------------
        BEGIN TRANSACTION;
            -- 2a. Society list (admin 21 only)
            IF @admin_id = @super_admin_id
            BEGIN
                SET @societies_json =
                (
                    SELECT  sr.soc_id AS [societyId],
                            CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE('KTS', sr.society_name)) AS [societyName]
                    FROM    dbo.usp_Get_Society_Active_Vendor_Staff sr WITH (NOLOCK) 
                    ORDER BY sr.soc_id DESC
                    FOR JSON PATH
                );
                SET @societies_json = ISNULL(@societies_json, N'[]');
            END
            -- 2b. Vendor staff (guards) - always returned
            SET @vendor_staff_json =
            (
                SELECT  v.vendor_id       AS [vendorId],
                        v.society_id      AS [societyId],
                        v.name            AS [vendorName],
                        CONCAT(v.cont_code,
                               CONVERT(VARCHAR(30), DECRYPTBYPASSPHRASE('KTS', v.phone))) AS [mobileNumber],
                        v.contract_start  AS [contractStart],
                        v.contract_end    AS [contractEnd],
                        sd.staff_id       AS [staffId],
                        CASE WHEN sd.staff_id IS NOT NULL THEN 'Guard' END AS [employeeType],
                        sd.employee_code  AS [employeeCode]
                FROM    dbo.Niv_Vendor v WITH (NOLOCK)
                LEFT JOIN dbo.Niv_Staff_Details sd WITH (NOLOCK)
                       ON sd.vendor_id  = v.vendor_id
                      AND sd.soc_id     = v.society_id
                      AND sd.staff_type = 'G'
                      AND sd.status     = 'A'
                WHERE   (@soc_id IS NULL OR v.society_id = @soc_id)
                ORDER BY v.vendor_id, sd.staff_id
                FOR JSON PATH
            );
            SET @vendor_staff_json = ISNULL(@vendor_staff_json, N'[]');
        COMMIT TRANSACTION;
        ------------------------------------------------------------------
        -- 3. Success response
        --    JSON_QUERY keeps the arrays as JSON (not escaped strings).
        --    A NULL "societies" value is omitted for non-super admins.
        ------------------------------------------------------------------
        SELECT  'success'                       AS [status],
                200                             AS [statusCode],
                @message                        AS [message],
                @trace_id                       AS [traceId],
                @timestamp                      AS [timestamp],
                JSON_QUERY(@societies_json)     AS [data.societies],
                JSON_QUERY(@vendor_staff_json)  AS [data.vendorStaff]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
    END TRY
    BEGIN CATCH
        -- Capture the error details first, since later statements overwrite them
        SELECT  @err_number  = ERROR_NUMBER(),
                @err_message = ERROR_MESSAGE(),
                @err_line    = ERROR_LINE();
        -- Roll back BEFORE logging, otherwise the log insert would be rolled back too
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        -- Log the error; a logging failure must never hide the original error
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES
                (@trace_id, OBJECT_NAME(@@PROCID), @err_number, @err_message, @err_line, GETDATE());
        END TRY
        BEGIN CATCH
            -- Intentionally ignored
        END CATCH
        -- Generic response: internal error details are never exposed to the client.
        -- The traceId lets support find the row in Niv_Error_Log.
        SELECT  'error'                                              AS [status],
                500                                                  AS [statusCode],
                N'An unexpected error occurred. Please contact support with the trace id.' AS [message],
                @trace_id                                            AS [traceId],
                @timestamp                                           AS [timestamp],
                'INTERNAL_SERVER_ERROR'                              AS [error.code]
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER;
    END CATCH
END
GO
