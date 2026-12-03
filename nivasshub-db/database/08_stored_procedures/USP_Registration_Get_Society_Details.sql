/****** Object:  StoredProcedure [dbo].[USP_Registration_Get_Society_Details]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkatesh Battina
-- Created:     Venkatesh Battina
-- Create date: 2026-09-21
-- Modified:    Venkata Ramana
-- Modified:    
-- Description: Registration module - returns the complete structure of a
--              society (Towers -> Floors -> Units) as a single JSON document.
--              Data is produced by dbo.fn_GetSocietyStructure. This
--              procedure adds input validation, a society existence check,
--              transaction handling, error handling and a single exit point.
--
--              Response uses a standard API envelope:
--                  statusCode : HTTP status code (plain integer)
--                  status     : "success" | "error"
--                  message    : Human-readable summary
--                  data       : Payload (null on error)
--                  errors     : Array of error objects (null on success)
--                  meta       : API version and UTC timestamp
--
-- HTTP status codes used:
--                  200 OK                    - Society structure returned
--                  400 Bad Request           - @socid not passed, NULL, <= 0
--                                              or above INT range
--                  404 Not Found             - Society is not registered/active
--                                              in Niv_Society_Registrations, or
--                                              it has no active towers
--                  500 Internal Server Error - Unexpected failure (details are NOT
--                                              exposed; see errorReference)
--
-- Parameters:
--                  @socid      BIGINT       - Society identifier (mandatory, > 0)
--                  @StatusCode INT OUTPUT   - HTTP status code, for the calling layer
--
-- Returns:     Single-row result set, one column:
--                  JsonResponse NVARCHAR(MAX) - JSON envelope described above
--
-- Usage:       DECLARE @StatusCode INT;
--              EXEC dbo.USP_Registration_Get_Society_Details
--                   @socid      = 33,
--                   @StatusCode = @StatusCode OUTPUT;
--
-- NOTES:
--   1. Validation order: (a) @socid passed and valid -> 400,
--      (b) society exists in Niv_Society_Registrations -> 404,
--      (c) fetch structure from the function -> 200 / 404.
--   2. Read-only procedure. The transaction is kept per project standard.
--      It gives no extra consistency under READ COMMITTED, and the
--      WITH (NOLOCK) hints bypass it anyway. For a true snapshot, enable
--      ALLOW_SNAPSHOT_ISOLATION, use SNAPSHOT isolation and remove NOLOCK.
--   3. If the caller already opened a transaction, this procedure joins it
--      and leaves commit/rollback to the caller.
--   4. @socid is BIGINT but the function accepts INT. Values above
--      2147483647 are rejected with 400 to avoid an arithmetic overflow.
--   5. Recommended index:
--        Niv_Society_Registrations (soc_id, isactive)
--   6. Normalisation (BCNF): this procedure stores no data, so BCNF does
--      not apply to it. Schema observations are in dbo.fn_GetSocietyStructure.
--
-- Change log:
--   Date        | Author         | Description
--   ------------|----------------|-----------------------------------------------
--   2026-09-21  | Venkata Ramana | Initial version.
--               |                | - Renamed from USP_Registration_Get_Socirty_Details
--               |                |   (spelling fix).
--               |                | - Result is now returned to the caller.
--               |                | - Added validation, TRY...CATCH, transaction
--               |                |   handling and HTTP status codes.
--               |                | - Added standard JSON response envelope.
--   2026-09-21  | Venkata Ramana | - @socid now defaults to NULL so a missing
--               |                |   parameter returns 400, not a SQL error.
--               |                | - Added existence check on
--               |                |   Niv_Society_Registrations (404).
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Registration_Get_Society_Details]
    @socid      BIGINT = NULL,
    @StatusCode INT    = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;   -- Any run-time error closes the transaction and jumps to CATCH
    -- -----------------------------------------------------------------
    -- Variable declarations
    -- -----------------------------------------------------------------
    DECLARE @JsonOutput     NVARCHAR(MAX)    = NULL;              -- Final JSON returned to the caller
    DECLARE @Status         NVARCHAR(10)     = N'success';
    DECLARE @Message        NVARCHAR(200)    = N'Society structure retrieved successfully.';
    DECLARE @Errors         NVARCHAR(MAX)    = NULL;              -- "errors" node of the envelope
    DECLARE @TranStarted    BIT              = 0;                 -- 1 = this procedure opened the transaction
    DECLARE @ErrorReference UNIQUEIDENTIFIER = NEWID();           -- Correlation id shown to caller on 500
    DECLARE @Timestamp      NVARCHAR(30)     = CONVERT(NVARCHAR(30), SYSUTCDATETIME(), 126) + N'Z';
    -- Error details, captured in CATCH for internal logging only
    DECLARE @ErrorNumber    INT;
    DECLARE @ErrorSeverity  INT;
    DECLARE @ErrorState     INT;
    DECLARE @ErrorLine      INT;
    DECLARE @ErrorMessage   NVARCHAR(4000);
    SET @StatusCode = 200;
    BEGIN TRY
        -- -------------------------------------------------------------
        -- Step 1: Validate that the society id is passed and valid
        --         -> 400 Bad Request
        --         (upper bound protects the BIGINT -> INT conversion)
        -- -------------------------------------------------------------
        IF @socid IS NULL OR @socid <= 0 OR @socid > 2147483647
        BEGIN
            SET @StatusCode = 400;
            SET @Status     = N'error';
            SET @Message    = N'Invalid request.';
            SET @Errors     = N'[{"code":"INVALID_SOCIETY_ID","field":"societyId","message":"societyId is required and must be a positive integer."}]';
        END
        ELSE
        BEGIN
            -- ---------------------------------------------------------
            -- Step 2: Begin transaction (only if none is already open)
            -- ---------------------------------------------------------
            IF @@TRANCOUNT = 0
            BEGIN
                BEGIN TRANSACTION;
                SET @TranStarted = 1;
            END
            -- ---------------------------------------------------------
            -- Step 3: Check that the society exists -> 404 Not Found
            -- ---------------------------------------------------------
            IF NOT EXISTS
            (
                SELECT 1
                FROM   Niv_Society_Registrations WITH (NOLOCK)
                WHERE  isactive = 'A'
                  AND  soc_id   = @socid
            )
            BEGIN
                SET @StatusCode = 404;
                SET @Status     = N'error';
                SET @Message    = N'Society not found.';
                SET @Errors     = N'[{"code":"SOCIETY_NOT_FOUND","field":"societyId","message":"No active society exists for the supplied societyId."}]';
            END
            ELSE
            BEGIN
                -- -----------------------------------------------------
                -- Step 4: Fetch the society structure.
                --         The function returns the full envelope for
                --         200 (OK) and 404 (no active towers).
                -- -----------------------------------------------------
                SET @JsonOutput = dbo.fn_GetSocietyStructure(CAST(@socid AS INT));
                -- -----------------------------------------------------
                -- Step 5: Sanity-check the function output.
                --         A NULL or malformed response is an internal
                --         failure, so raise it and let CATCH build the 500.
                -- -----------------------------------------------------
                IF @JsonOutput IS NULL OR ISJSON(@JsonOutput) = 0
                    THROW 50001, N'dbo.fn_GetSocietyStructure returned a NULL or invalid JSON response.', 1;
                SET @StatusCode = TRY_CAST(JSON_VALUE(@JsonOutput, '$.statusCode') AS INT);
                IF @StatusCode IS NULL
                    THROW 50002, N'dbo.fn_GetSocietyStructure response has no statusCode.', 1;
            END
            -- ---------------------------------------------------------
            -- Step 6: Commit (only if this procedure started it)
            -- ---------------------------------------------------------
            IF @TranStarted = 1
            BEGIN
                COMMIT TRANSACTION;
                SET @TranStarted = 0;
            END
        END
    END TRY
    BEGIN CATCH
        -- -------------------------------------------------------------
        -- Capture error details first (they are reset by the next statement)
        -- -------------------------------------------------------------
        SELECT
            @ErrorNumber   = ERROR_NUMBER(),
            @ErrorSeverity = ERROR_SEVERITY(),
            @ErrorState    = ERROR_STATE(),
            @ErrorLine     = ERROR_LINE(),
            @ErrorMessage  = ERROR_MESSAGE();
        -- Roll back only a transaction this procedure started
        IF @TranStarted = 1 AND XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @TranStarted = 0;
        SET @JsonOutput  = NULL;   -- Discard any partial output
        -- TODO: persist the details for support, keyed by @ErrorReference, e.g.
        --   INSERT INTO dbo.Niv_ErrorLog
        --          (error_reference, procedure_name, error_number, error_severity,
        --           error_state, error_line, error_message, created_on)
        --   VALUES (@ErrorReference, OBJECT_NAME(@@PROCID), @ErrorNumber, @ErrorSeverity,
        --           @ErrorState, @ErrorLine, @ErrorMessage, SYSUTCDATETIME());
        -- -------------------------------------------------------------
        -- 500 Internal Server Error. Internal details are deliberately
        -- not returned. The caller gets a reference id instead.
        -- -------------------------------------------------------------
        SET @StatusCode = 500;
        SET @Status     = N'error';
        SET @Message    = N'An unexpected error occurred while processing the request.';
        SET @Errors     =
        (
            SELECT
                N'INTERNAL_SERVER_ERROR'                       AS code,
                N'Please contact support with this reference.' AS [message],
                CONVERT(NVARCHAR(36), @ErrorReference)         AS errorReference
            FOR JSON PATH, INCLUDE_NULL_VALUES
        );
    END CATCH
    -- -----------------------------------------------------------------
    -- Step 7: Build the envelope for procedure-generated responses
    --         (400, 404 and 500). Function responses are passed through.
    -- -----------------------------------------------------------------
    IF @JsonOutput IS NULL
    BEGIN
        SET @JsonOutput =
        (
            SELECT
                @StatusCode         AS statusCode,
                @Status             AS [status],
                @Message            AS [message],
                CAST(NULL AS NVARCHAR(MAX)) AS [data],
                JSON_QUERY(@Errors) AS errors,
                JSON_QUERY((
                    SELECT
                        N'v1'      AS apiVersion,
                        @Timestamp AS [timestamp]
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
                ))                  AS meta
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    -- -----------------------------------------------------------------
    -- Step 8: Return the response (single exit point)
    -- -----------------------------------------------------------------
    SELECT @JsonOutput AS JsonResponse;
END
GO
