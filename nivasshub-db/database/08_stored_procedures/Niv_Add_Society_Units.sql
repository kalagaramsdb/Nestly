/****** Object:  StoredProcedure [dbo].[Niv_Add_Society_Units]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:        Venkata Ramana
-- Created By:    Venkata Ramana
-- Create Date:   21-Sep-2026
-- Modified By:   Venkata Ramana
-- Modified Date: 21-Sep-2026
-- Description:   Manages society units (flats) for the logged-in admin's society.
--                Supports four actions through a single entry point:
--                    ADD     - create a new unit under an active tower / floor
--                    UPDATE  - modify an existing, non-deleted unit
--                    DELETE  - soft delete a unit (status 'A' -> 'D')
--                    RESTORE - restore a soft-deleted unit (status 'D' -> 'A')
--
--                Processing flow:
--                    1. Sanitise input (trim / NULL handling / upper-case action)
--                    2. Authenticate the session token (missing / invalid / expired)
--                    3. Validate action and the inputs required for that action
--                    4. Validate reference data (society, tower, floor)
--                    5. BEGIN TRAN -> unit-level checks (exists, state, duplicate) -> DML -> COMMIT
--                    6. Return a single JSON envelope (see "Returns")
--
-- Parameters:
--                @session_token VARCHAR(MAX)  Required. Plain admin session token.
--                @tower_id      BIGINT        Required for ADD / UPDATE.
--                @floor_id      BIGINT        Required for ADD / UPDATE.
--                @unit_number   VARCHAR(150)  Required for ADD / UPDATE. Entered WITHOUT the tower code;
--                                             the tower code is prefixed automatically (e.g. 'A' + '101' = 'A101').
--                @unit_type     VARCHAR(150)  Required for ADD / UPDATE (e.g. '2BHK').
--                @carpet_area   VARCHAR(100)  Required for ADD / UPDATE. Must be a number greater than 0.
--                @super_area    VARCHAR(100)  Required for ADD / UPDATE. Must be a number greater than 0
--                                             and not less than @carpet_area.
--                @action        VARCHAR(250)  ADD (default) | UPDATE | DELETE | RESTORE (case-insensitive).
--                @unit_id       BIGINT        Required for UPDATE / DELETE / RESTORE. Ignored for ADD.
--
-- Returns:       One row, one column containing a JSON document:
--                {
--                  "success"   : true | false,
--                  "statusCode": <HTTP status code, see table below>,
--                  "errorCode" : null | "<MACHINE_READABLE_CODE>",
--                  "message"   : "<human readable message>",
--                  "data"      : null | { unitId, societyId, towerId, floorId, unitNumber,
--                                         unitType, carpetArea, superArea, status },
--                  "timestamp" : "<UTC time, ISO-8601>"
--                }
--
--                HTTP status codes used
--                ----------------------------------------------------------------------------
--                200 OK                     UPDATE / DELETE / RESTORE completed
--                201 Created                ADD completed
--                400 Bad Request            Missing / malformed input, invalid action
--                401 Unauthorized           Session token missing, invalid or expired
--                403 Forbidden              Society is not in active state
--                404 Not Found              Tower, floor or unit not found
--                409 Conflict               Duplicate unit number, or action not valid for current unit state
--                500 Internal Server Error  Unexpected failure (transaction is rolled back)
--
--                Error codes (errorCode)
--                ----------------------------------------------------------------------------
--                SESSION_TOKEN_MISSING, SESSION_TOKEN_INVALID, SESSION_EXPIRED, SOCIETY_INACTIVE,
--                INVALID_ACTION, UNIT_ID_REQUIRED, TOWER_ID_REQUIRED, FLOOR_ID_REQUIRED,
--                UNIT_NUMBER_REQUIRED, UNIT_TYPE_REQUIRED, INVALID_CARPET_AREA, INVALID_SUPER_AREA,
--                INVALID_AREA_RANGE, UNIT_NUMBER_TOO_LONG, TOWER_NOT_FOUND, FLOOR_NOT_FOUND,
--                UNIT_NOT_FOUND, UNIT_DELETED, ALREADY_DELETED, NOT_DELETED, DUPLICATE_UNIT,
--                DUPLICATE_UNIT_DELETED, INTERNAL_ERROR
--
-- Assumptions:   1. dbo.Niv_Units has an IDENTITY primary key named unit_id.
--                2. dbo.Niv_Units.status uses 'A' = Active and 'D' = Deleted (soft delete).
--                3. Unit number is unique per (soc_id, tower_id), irrespective of floor.
--                4. updated_on keeps the original convention of 1900-01-01 (CAST(0 AS DATETIME))
--                   for "never updated". Change to NULL if the column allows it.
--                5. The HTTP status is returned INSIDE the JSON; the API layer must map
--                   "statusCode" to the real HTTP response status.
--
-- Change Log
-- ----------------------------------------------------------------------------------------
-- Version  Date         Author           Description
-- -------  -----------  ---------------  ---------------------------------------------------
-- 1.0      (original)   Venkata Ramana   Initial version - ADD only, no response, no transaction.
-- 2.0      21-Sep-2026  Venkata Ramana   Refactor:
--                                        - Fixed validation flow: failed validations previously
--                                          fell through and the INSERT still executed.
--                                        - Fixed missing "Finish" label / no response being returned.
--                                        - Fixed misspelt parameter @unit_numebr -> @unit_number.
--                                        - Fixed silent truncation when tower code was prefixed to a
--                                          VARCHAR(150) variable (now uses a separate, wider variable
--                                          with an explicit length check).
--                                        - Fixed NULL unit number when tower code was not found
--                                          (tower is validated first; NULL tower code -> '').
--                                        - Removed LTRIM/RTRIM and comparison to '' on BIGINT
--                                          parameters (now NULL / <= 0 checks).
--                                        - Added duplicate unit check (with UPDLOCK/HOLDLOCK to be
--                                          safe under concurrency).
--                                        - Added numeric validation for carpet/super area.
--                                        - Removed NOLOCK hints on validation reads (dirty reads).
--                                        - Removed unnecessary ROWLOCK hint on INSERT.
--                                        - Added SET XACT_ABORT ON, TRY/CATCH, BEGIN/COMMIT/ROLLBACK.
--                                        - Implemented UPDATE, DELETE (soft) and RESTORE actions.
--                                        - Replaced free-text responses with a standard JSON envelope,
--                                          HTTP-aligned status codes and machine-readable error codes.
--                                        - Normalised code: CREATE OR ALTER, dbo. schema prefix,
--                                          upper-case keywords, snake_case variables, constants for
--                                          status values, consistent 4-space indentation.
-- =============================================
CREATE   PROCEDURE [dbo].[Niv_Add_Society_Units]
    @session_token VARCHAR(MAX),
    @tower_id      BIGINT       = NULL,
    @floor_id      BIGINT       = NULL,
    @unit_number   VARCHAR(150) = NULL,
    @unit_type     VARCHAR(150) = NULL,
    @carpet_area   VARCHAR(100) = NULL,
    @super_area    VARCHAR(100) = NULL,
    @action        VARCHAR(250) = 'ADD',
    @unit_id       BIGINT       = NULL
AS
BEGIN
    -- NOCOUNT: prevents "rows affected" messages from interfering with the JSON result set.
    SET NOCOUNT ON;
    -- XACT_ABORT: any run-time error automatically dooms the transaction (safe rollback).
    SET XACT_ABORT ON;
    -- -----------------------------------------------------------------
    -- Constants
    -- -----------------------------------------------------------------
    DECLARE @pass_phrase            VARCHAR(100) = 'KTS';   -- TODO: move to secure configuration (do not hard-code secrets)
    DECLARE @status_active          CHAR(1)      = 'A';     -- Unit / master record is active
    DECLARE @status_deleted         CHAR(1)      = 'D';     -- Unit is soft deleted
    DECLARE @max_unit_number_length INT          = 150;     -- Length of Niv_Units.unit_number
    -- -----------------------------------------------------------------
    -- Session details (populated from Niv_Admin_Sessions)
    -- -----------------------------------------------------------------
    DECLARE @soc_id         BIGINT;
    DECLARE @admin_uid      BIGINT;     -- reserved for created_by / updated_by audit columns
    DECLARE @session_expiry DATETIME;
    -- -----------------------------------------------------------------
    -- Working variables
    -- -----------------------------------------------------------------
    DECLARE @tower_code        VARCHAR(100);
    DECLARE @full_unit_number  VARCHAR(300);            -- tower code + unit number
    DECLARE @carpet_area_value DECIMAL(18, 2);
    DECLARE @super_area_value  DECIMAL(18, 2);
    DECLARE @current_status    CHAR(1);                 -- current status of the unit being changed
    DECLARE @dup_status        CHAR(1);                 -- status of a unit already holding the same number
    DECLARE @dup_exclude_id    BIGINT;                  -- unit to exclude from duplicate check (self on UPDATE)
    -- -----------------------------------------------------------------
    -- Response variables (defaults to a generic failure)
    -- -----------------------------------------------------------------
    DECLARE @is_success  BIT            = 0;
    DECLARE @status_code INT            = 500;
    DECLARE @error_code  VARCHAR(50)    = 'INTERNAL_ERROR';
    DECLARE @message     VARCHAR(500)   = 'An unexpected error occurred. Please try again later.';
    DECLARE @data        NVARCHAR(MAX)  = NULL;
    -- -----------------------------------------------------------------
    -- 1. Sanitise input
    -- -----------------------------------------------------------------
    SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
    SET @unit_number   = LTRIM(RTRIM(ISNULL(@unit_number, '')));
    SET @unit_type     = LTRIM(RTRIM(ISNULL(@unit_type, '')));
    SET @carpet_area   = LTRIM(RTRIM(ISNULL(@carpet_area, '')));
    SET @super_area    = LTRIM(RTRIM(ISNULL(@super_area, '')));
    SET @action        = UPPER(LTRIM(RTRIM(ISNULL(@action, ''))));
    SET @tower_id      = ISNULL(@tower_id, 0);
    SET @floor_id      = ISNULL(@floor_id, 0);
    SET @unit_id       = ISNULL(@unit_id, 0);
    BEGIN TRY
        -- -------------------------------------------------------------
        -- 2. Authenticate the session
        -- -------------------------------------------------------------
        IF @session_token = ''
        BEGIN
            SET @status_code = 401;
            SET @error_code  = 'SESSION_TOKEN_MISSING';
            SET @message     = 'Process declined! Session token is missing.';
            GOTO Finish;
        END
        -- Tokens are stored encrypted, so the stored value is decrypted for comparison.
        -- If the same token exists more than once, the latest expiry wins.
        SELECT TOP (1)
               @admin_uid      = admin_user_id,
               @session_expiry = expires_at,
               @soc_id         = soc_id
        FROM   dbo.Niv_Admin_Sessions
        WHERE  CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@pass_phrase, session_token)) = @session_token
        ORDER BY expires_at DESC;
        IF @admin_uid IS NULL OR ISNULL(@soc_id, 0) <= 0
        BEGIN
            SET @status_code = 401;
            SET @error_code  = 'SESSION_TOKEN_INVALID';
            SET @message     = 'Process declined! Invalid session token.';
            GOTO Finish;
        END
        IF @session_expiry <= GETDATE()
        BEGIN
            SET @status_code = 401;
            SET @error_code  = 'SESSION_EXPIRED';
            SET @message     = 'Process declined! Session has expired. Please log in again.';
            GOTO Finish;
        END
        -- -------------------------------------------------------------
        -- 3. Validate action and the inputs required for that action
        -- -------------------------------------------------------------
        IF @action NOT IN ('ADD', 'UPDATE', 'DELETE', 'RESTORE')
        BEGIN
            SET @status_code = 400;
            SET @error_code  = 'INVALID_ACTION';
            SET @message     = 'Invalid action. Allowed values are ADD, UPDATE, DELETE and RESTORE.';
            GOTO Finish;
        END
        -- UPDATE / DELETE / RESTORE operate on an existing unit
        IF @action IN ('UPDATE', 'DELETE', 'RESTORE') AND @unit_id <= 0
        BEGIN
            SET @status_code = 400;
            SET @error_code  = 'UNIT_ID_REQUIRED';
            SET @message     = 'Please provide the unit details.';
            GOTO Finish;
        END
        -- ADD / UPDATE carry the full unit payload
        IF @action IN ('ADD', 'UPDATE')
        BEGIN
            IF @tower_id <= 0
            BEGIN
                SET @status_code = 400;
                SET @error_code  = 'TOWER_ID_REQUIRED';
                SET @message     = 'Please provide the tower details.';
                GOTO Finish;
            END
            IF @floor_id <= 0
            BEGIN
                SET @status_code = 400;
                SET @error_code  = 'FLOOR_ID_REQUIRED';
                SET @message     = 'Please provide the floor details.';
                GOTO Finish;
            END
            IF @unit_number = ''
            BEGIN
                SET @status_code = 400;
                SET @error_code  = 'UNIT_NUMBER_REQUIRED';
                SET @message     = 'Please provide the unit number.';
                GOTO Finish;
            END
            IF @unit_type = ''
            BEGIN
                SET @status_code = 400;
                SET @error_code  = 'UNIT_TYPE_REQUIRED';
                SET @message     = 'Please provide the unit type.';
                GOTO Finish;
            END
            -- Areas are stored as text, so make sure they really are positive numbers
            SET @carpet_area_value = TRY_CAST(@carpet_area AS DECIMAL(18, 2));
            SET @super_area_value  = TRY_CAST(@super_area  AS DECIMAL(18, 2));
            IF @carpet_area_value IS NULL OR @carpet_area_value <= 0
            BEGIN
                SET @status_code = 400;
                SET @error_code  = 'INVALID_CARPET_AREA';
                SET @message     = 'Carpet area must be a number greater than zero.';
                GOTO Finish;
            END
            IF @super_area_value IS NULL OR @super_area_value <= 0
            BEGIN
                SET @status_code = 400;
                SET @error_code  = 'INVALID_SUPER_AREA';
                SET @message     = 'Super area must be a number greater than zero.';
                GOTO Finish;
            END
            IF @super_area_value < @carpet_area_value
            BEGIN
                SET @status_code = 400;
                SET @error_code  = 'INVALID_AREA_RANGE';
                SET @message     = 'Super area cannot be less than carpet area.';
                GOTO Finish;
            END
        END
        -- -------------------------------------------------------------
        -- 4. Validate reference data (read-only, outside the transaction)
        -- -------------------------------------------------------------
        IF NOT EXISTS (SELECT 1
                       FROM   dbo.Niv_Society_Registrations
                       WHERE  soc_id = @soc_id
                         AND  isactive = @status_active)
        BEGIN
            SET @status_code = 403;
            SET @error_code  = 'SOCIETY_INACTIVE';
            SET @message     = 'The society is not in active state.';
            GOTO Finish;
        END
        IF @action IN ('ADD', 'UPDATE')
        BEGIN
            -- Tower must belong to the society and be active; its code is needed for the unit number prefix
            SELECT @tower_code = tower_code
            FROM   dbo.Niv_Towers
            WHERE  soc_id   = @soc_id
              AND  tower_id = @tower_id
              AND  isactive = @status_active;
            IF @@ROWCOUNT = 0
            BEGIN
                SET @status_code = 404;
                SET @error_code  = 'TOWER_NOT_FOUND';
                SET @message     = 'Invalid tower details.';
                GOTO Finish;
            END
            -- Floor must belong to the same society and tower and be active
            IF NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Floors
                           WHERE  soc_id   = @soc_id
                             AND  tower_id = @tower_id
                             AND  floor_id = @floor_id
                             AND  isactive = @status_active)
            BEGIN
                SET @status_code = 404;
                SET @error_code  = 'FLOOR_NOT_FOUND';
                SET @message     = 'Invalid floor details.';
                GOTO Finish;
            END
            -- Final unit number = tower code + entered unit number (e.g. 'A' + '101' = 'A101').
            -- Built in a separate, wider variable so the value is never silently truncated.
            SET @full_unit_number = ISNULL(@tower_code, '') + @unit_number;
            IF LEN(@full_unit_number) > @max_unit_number_length
            BEGIN
                SET @status_code = 400;
                SET @error_code  = 'UNIT_NUMBER_TOO_LONG';
                SET @message     = 'Unit number (including tower code) cannot exceed '
                                 + CAST(@max_unit_number_length AS VARCHAR(10)) + ' characters.';
                GOTO Finish;
            END
        END
        -- -------------------------------------------------------------
        -- 5. Transactional work
        -- -------------------------------------------------------------
        BEGIN TRANSACTION;
        -- 5a. UPDATE / DELETE / RESTORE: lock the target unit and verify its current state
        IF @action IN ('UPDATE', 'DELETE', 'RESTORE')
        BEGIN
            SELECT @current_status = status
            FROM   dbo.Niv_Units WITH (UPDLOCK, ROWLOCK)
            WHERE  units_id = @unit_id
              AND  soc_id  = @soc_id;      -- society from session: an admin can only touch own units
            IF @current_status IS NULL
            BEGIN
                SET @status_code = 404;
                SET @error_code  = 'UNIT_NOT_FOUND';
                SET @message     = 'Unit not found.';
                GOTO Finish;
            END
            IF @action = 'UPDATE' AND @current_status = @status_deleted
            BEGIN
                SET @status_code = 409;
                SET @error_code  = 'UNIT_DELETED';
                SET @message     = 'A deleted unit cannot be updated. Restore it first.';
                GOTO Finish;
            END
            IF @action = 'DELETE' AND @current_status = @status_deleted
            BEGIN
                SET @status_code = 409;
                SET @error_code  = 'ALREADY_DELETED';
                SET @message     = 'Unit is already deleted.';
                GOTO Finish;
            END
            IF @action = 'RESTORE' AND @current_status <> @status_deleted
            BEGIN
                SET @status_code = 409;
                SET @error_code  = 'NOT_DELETED';
                SET @message     = 'Only deleted units can be restored.';
                GOTO Finish;
            END
            -- TODO (DELETE): block deletion when the unit is linked to residents / members / dues.
        END
        -- 5b. ADD / UPDATE: unit number must be unique within the tower
        --     UPDLOCK + HOLDLOCK keeps concurrent requests from inserting the same number.
        IF @action IN ('ADD', 'UPDATE')
        BEGIN
            SET @dup_exclude_id = CASE WHEN @action = 'UPDATE' THEN @unit_id ELSE 0 END;
            SELECT TOP (1) @dup_status = status
            FROM   dbo.Niv_Units WITH (UPDLOCK, HOLDLOCK)
            WHERE  soc_id      = @soc_id
              AND  tower_id    = @tower_id
              AND  unit_number = @full_unit_number
              AND  units_id    <> @dup_exclude_id
            ORDER BY CASE WHEN status = @status_deleted THEN 1 ELSE 0 END;   -- active duplicate reported first
            IF @dup_status IS NOT NULL
            BEGIN
                SET @status_code = 409;
                SET @error_code  = CASE WHEN @dup_status = @status_deleted
                                        THEN 'DUPLICATE_UNIT_DELETED'
                                        ELSE 'DUPLICATE_UNIT' END;
                SET @message     = CASE WHEN @dup_status = @status_deleted
                                        THEN 'A deleted unit with this number already exists. Restore it instead.'
                                        ELSE 'A unit with this number already exists in the tower.' END;
                GOTO Finish;
            END
        END
        -- 5c. Perform the requested action
        IF @action = 'ADD'
        BEGIN
            INSERT INTO dbo.Niv_Units
                   (tower_id, floor_id, unit_number, unit_type_bhk, carpet_area, super_area,
                    status, created_on, updated_on, soc_id)
            VALUES (@tower_id, @floor_id, @full_unit_number, @unit_type, @carpet_area, @super_area,
                    @status_active, GETDATE(), CAST(0 AS DATETIME), @soc_id);
            SET @unit_id     = CAST(SCOPE_IDENTITY() AS BIGINT);
            SET @status_code = 201;
            SET @message     = 'Unit added successfully.';
        END
        ELSE IF @action = 'UPDATE'
        BEGIN
            UPDATE dbo.Niv_Units
            SET    tower_id      = @tower_id,
                   floor_id      = @floor_id,
                   unit_number   = @full_unit_number,
                   unit_type_bhk = @unit_type,
                   carpet_area   = @carpet_area,
                   super_area    = @super_area,
                   updated_on    = GETDATE()
            WHERE  units_id = @unit_id
              AND  soc_id  = @soc_id;
            SET @status_code = 200;
            SET @message     = 'Unit updated successfully.';
        END
        ELSE IF @action = 'DELETE'
        BEGIN
            UPDATE dbo.Niv_Units
            SET    status     = @status_deleted,
                   updated_on = GETDATE()
            WHERE  units_id = @unit_id
              AND  soc_id  = @soc_id;
            SET @status_code = 200;
            SET @message     = 'Unit deleted successfully.';
        END
        ELSE IF @action = 'RESTORE'
        BEGIN
            UPDATE dbo.Niv_Units
            SET    status     = @status_active,
                   updated_on = GETDATE()
            WHERE  units_id = @unit_id
              AND  soc_id  = @soc_id;
            SET @status_code = 200;
            SET @message     = 'Unit restored successfully.';
        END
        -- 5d. Build the "data" payload from the saved row (inside the transaction, before COMMIT)
        --SET @data = (SELECT u.units_id       AS unitId,
        --                    u.soc_id        AS societyId,
        --                    u.tower_id      AS towerId,
        --                    u.floor_id      AS floorId,
        --                    u.unit_number   AS unitNumber,
        --                    u.unit_type_bhk AS unitType,
        --                    u.carpet_area   AS carpetArea,
        --                    u.super_area    AS superArea,
        --                    u.status        AS status
        --             FROM   dbo.Niv_Units AS u
        --             WHERE  u.units_id = @unit_id
        --               AND  u.soc_id  = @soc_id
        --             FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
        COMMIT TRANSACTION;
        SET @is_success = 1;
        SET @error_code = NULL;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        SET @is_success = 0;
        SET @data       = NULL;
        IF ERROR_NUMBER() IN (2601, 2627)
        BEGIN
            -- Unique index violation (only possible if a unique index exists and a race occurred)
            SET @status_code = 409;
            SET @error_code  = 'DUPLICATE_UNIT';
            SET @message     = 'A unit with this number already exists in the tower.';
        END
        ELSE
        BEGIN
            -- Never expose raw SQL error text to the client
            SET @status_code = 500;
            SET @error_code  = 'INTERNAL_ERROR';
            SET @message     = 'An unexpected error occurred while processing the request. Please try again later.';
            -- TODO: log the technical details for support, e.g.
            -- INSERT INTO dbo.Niv_Error_Logs (proc_name, error_number, error_message, error_line, created_on)
            -- VALUES (ERROR_PROCEDURE(), ERROR_NUMBER(), ERROR_MESSAGE(), ERROR_LINE(), GETDATE());
        END
    END CATCH
    -- -----------------------------------------------------------------
    -- 6. Single exit point: every path (success, validation failure, error) returns the same JSON envelope
    -- -----------------------------------------------------------------
    Finish:
    -- Validation failures raised after BEGIN TRANSACTION land here with the transaction still open
    IF @is_success = 0 AND @@TRANCOUNT > 0
        ROLLBACK TRANSACTION;
    SELECT @is_success                                            AS [success],
           @status_code                                           AS [statusCode],
           @error_code                                            AS [errorCode],
           @message                                               AS [message],
           --JSON_QUERY(@data)                                      AS [data],
           CONVERT(VARCHAR(23), SYSUTCDATETIME(), 126) + 'Z'      AS [timestamp]
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES;
END
GO
