/****** Object:  StoredProcedure [dbo].[USP_Vendor_Login_Web_Get]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  2026-11-05
-- Modified by:  Venkata Ramana
-- Modified:     2026-11-05
-- Description:  Returns all active societies and countries as one JSON
--               envelope for the vendor login web screen.
--
--               Behaviour:
--                 * Success : returns the envelope built by
--                             dbo.fn_GetCountriesAndSocieties_Web_Vendor_Login
--                             (HTTP 200).
--                 * Failure : rolls back any transaction this procedure
--                             started, writes the error to dbo.Niv_Error_Log,
--                             and returns a generic error envelope (HTTP 500)
--                             carrying a traceId. Internal error text is never
--                             returned to the client.
--
-- Parameters:   None
--
-- Returns:      Single-row, single-column result set named "response",
--               containing NVARCHAR(MAX) JSON.
--
--               Success (code 200):
--               {
--                 "status" : "success",
--                 "code"   : 200,
--                 "message": "Societies and countries retrieved successfully.",
--                 "data"   : { "societies": [...], "countries": [...] },
--                 "meta"   : { "societyCount": 0, "countryCount": 0 }
--               }
--
--               Error (code 500):
--               {
--                 "status" : "error",
--                 "code"   : 500,
--                 "message": "Unable to retrieve societies and countries.",
--                 "data"   : null,
--                 "errors" : [ { "code": "INTERNAL_SERVER_ERROR",
--                                "traceId": "<guid>" } ],
--                 "meta"   : { "traceId": "<guid>",
--                              "timestamp": "2026-11-05T10:15:30.123Z",
--                              "apiVersion": "1.0" }
--               }
--
-- Usage:        EXEC dbo.USP_Vendor_Login_Web_Get;
--
-- Dependencies: dbo.fn_GetCountriesAndSocieties_Web_Vendor_Login
--               dbo.Niv_Error_Log
--
-- Change log
-- ---------------------------------------------------------------------------
-- Date          Author           Description
-- ---------------------------------------------------------------------------
-- 2026-11-05    Venkata Ramana   Initial version.
-- 2026-11-05    Venkata Ramana   CREATE OR ALTER and dbo schema; added
--                                XACT_ABORT, BEGIN/COMMIT TRANSACTION with
--                                nesting-safe rollback; error logging to
--                                dbo.Niv_Error_Log; traceId correlation;
--                                envelope aligned with the function (status/
--                                code/message/data/errors/meta); validates the
--                                function output; removed ERROR_NUMBER from
--                                the client response; corrected message and
--                                spelling.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Vendor_Login_Web_Get]
AS
BEGIN
    -- Suppress "rows affected" messages so they do not interfere with the result set.
    SET NOCOUNT ON;
    -- Any run-time error dooms the transaction and jumps to CATCH.
    SET XACT_ABORT ON;
    ---------------------------------------------------------------------------
    -- Variables
    ---------------------------------------------------------------------------
    DECLARE
        @TraceId        UNIQUEIDENTIFIER = NEWID(),   -- Correlates client response and log row
        @Response       NVARCHAR(MAX),                -- JSON returned to the caller
        @StartedTran    BIT              = 0,         -- 1 when this procedure opened the transaction
        @ErrorNumber    INT,
        @ErrorMessage   NVARCHAR(4000),
        @ErrorLine      INT,
        @ProcedureName  NVARCHAR(200);
    BEGIN TRY
        -----------------------------------------------------------------------
        -- Open a transaction only if the caller has not already opened one
        -----------------------------------------------------------------------
        IF @@TRANCOUNT = 0
        BEGIN
            BEGIN TRANSACTION;
            SET @StartedTran = 1;
        END;
        -----------------------------------------------------------------------
        -- Build the response
        -----------------------------------------------------------------------
        SET @Response = dbo.fn_GetCountriesAndSocieties_Web_Vendor_Login();
        -- Guard against a silent failure inside the function
        IF @Response IS NULL OR ISJSON(@Response) = 0
            THROW 50001, N'The function returned an empty or invalid JSON response.', 1;
        IF @StartedTran = 1
            COMMIT TRANSACTION;
        -----------------------------------------------------------------------
        -- Success (HTTP 200 is carried inside the envelope)
        -----------------------------------------------------------------------
        SELECT @Response AS response;
    END TRY
    BEGIN CATCH
        ---------------------------------------------------------------------
        -- 1. Capture error details before anything else runs
        ---------------------------------------------------------------------
        SELECT
            @ErrorNumber   = ERROR_NUMBER(),
            @ErrorMessage  = LEFT(ERROR_MESSAGE(), 4000),
            @ErrorLine     = ERROR_LINE(),
            @ProcedureName = LEFT(COALESCE(ERROR_PROCEDURE(), OBJECT_NAME(@@PROCID)), 200);
        ---------------------------------------------------------------------
        -- 2. Roll back first, so the log row is not undone by the rollback.
        --    XACT_STATE() = -1 means the transaction is uncommittable and
        --    must be rolled back, even if the caller opened it.
        ---------------------------------------------------------------------
        IF XACT_STATE() = -1
           OR (XACT_STATE() = 1 AND @StartedTran = 1)
            ROLLBACK TRANSACTION;
        ---------------------------------------------------------------------
        -- 3. Write to the error log. A logging failure must never hide the
        --    original error from the caller, so it is swallowed here.
        ---------------------------------------------------------------------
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
                @ProcedureName,
                @ErrorNumber,
                @ErrorMessage,
                @ErrorLine,
                GETUTCDATE()
            );
        END TRY
        BEGIN CATCH
            -- Intentionally empty: see step 3.
        END CATCH;
        ---------------------------------------------------------------------
        -- 4. Return a generic error envelope (HTTP 500)
        ---------------------------------------------------------------------
        SET @Response =
        (
            SELECT
                'error'                                              AS [status],
                500                                                  AS [code],
                N'Unable to retrieve societies and countries.'       AS [message],
                CAST(NULL AS NVARCHAR(1))                            AS [data],
                JSON_QUERY
                (
                    (
                        SELECT
                            'INTERNAL_SERVER_ERROR'                  AS [code],
                            CONVERT(VARCHAR(36), @TraceId)           AS [traceId]
                        FOR JSON PATH
                    )
                )                                                    AS [errors],
                CONVERT(VARCHAR(36), @TraceId)                       AS [meta.traceId],
                CONVERT(VARCHAR(27), SYSUTCDATETIME(), 126) + 'Z'    AS [meta.timestamp],
                N'1.0'                                               AS [meta.apiVersion]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
        SELECT @Response AS response;
    END CATCH
END
GO
