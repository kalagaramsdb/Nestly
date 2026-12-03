/****** Object:  StoredProcedure [dbo].[USP_Add_Society_Towers]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================================================
-- Procedure    : dbo.USP_Add_Society_Towers
-- Author       : Venkata Ramana
-- Create date  : 2026-0-21
-- Modified     : 21-Sep-2026 (see Change log)
-- Modified     : Venkata Ramana
-- Description  : Adds, updates, soft-deletes or restores a tower belonging to
--                the society linked to the caller's admin session.
--                The floors of the tower (dbo.Niv_Floors) are kept in step
--                with the tower: one row per floor is created on ADD, synced
--                on UPDATE, soft-deleted on DELETE and re-activated on RESTORE.
--
-- Parameters   : @session_token  Required for every action.
--                @tower_name     Required for ADD / UPDATE.
--                @tower_code     Required for ADD / UPDATE.
--                @total_units    Required for ADD / UPDATE (must be > 0).
--                @nof_floors     Required for ADD / UPDATE (must be > 0).
--                @action         ADD (default) | UPDATE | DELETE | RESTORE.
--                @tower_id       Required for UPDATE / DELETE / RESTORE.
--                                Ignored for ADD.
--
-- Returns      : A single JSON document (always one row, one column):
--                {
--                  "success"   : true | false,
--                  "statusCode": 200 | 201 | 400 | 401 | 404 | 409 | 500,
--                  "message"   : "Human readable message",
--                  "data"      : { towerId, towerName, towerCode,
--                                  totalFloors, totalUnits, status } | null,
--                  "error"     : { "code": "...", "details": [ {field, message} ] } | null,
--                  "timestamp" : "2026-09-21T10:15:30.123Z"
--                }
--
-- HTTP codes   : 200 OK            UPDATE / DELETE / RESTORE succeeded
--                201 Created       ADD succeeded
--                400 Bad Request   Missing / invalid input, invalid action
--                401 Unauthorized  Missing, invalid or expired session token
--                404 Not Found     Tower does not exist for this society
--                409 Conflict      Duplicate name / code, or tower is not in a
--                                  status that allows the requested action
--                500 Server Error  Unexpected failure (details are not leaked)
--
-- Examples     : EXEC dbo.USP_Add_Society_Towers @session_token = 'abc', @tower_name = 'Tower A',
--                     @tower_code = 'TA', @total_units = 80, @nof_floors = 10, @action = 'ADD';
--                EXEC dbo.USP_Add_Society_Towers @session_token = 'abc', @tower_name = 'Tower A',
--                     @tower_code = 'TA', @total_units = 80, @nof_floors = 12, @action = 'UPDATE', @tower_id = 5;
--                EXEC dbo.USP_Add_Society_Towers @session_token = 'abc', @action = 'DELETE',  @tower_id = 5;
--                EXEC dbo.USP_Add_Society_Towers @session_token = 'abc', @action = 'RESTORE', @tower_id = 5;
--
-- Change log
-- -----------------------------------------------------------------------------
-- 21-Sep-2026  Rewrite. Bugs fixed:
--   1.  Validation errors were set but never returned, and processing carried
--       on to the INSERT / UPDATE. Now every failure stops execution and is
--       returned to the caller.
--   2.  No response was ever returned. Now returns a standard JSON envelope.
--   3.  UPDATE / DELETE / RESTORE used "tower_id = (SELECT * FROM ...)" which
--       is invalid SQL (scalar subquery cannot use *). Now uses @tower_id.
--   4.  UPDATE had "soc_id = 1" hard-coded inside the subquery (cross-tenant
--       data leak). Society is now always taken from the session.
--   5.  Session was not validated: unknown token left @soc_id NULL and expiry
--       was never checked. Now returns 401 for missing / invalid / expired.
--   6.  Duplicate-name check ran for every action and ignored tower status, so
--       UPDATE / DELETE / RESTORE could never succeed. Now applies only to
--       ADD / UPDATE / RESTORE, compares active towers only and excludes the
--       tower being changed. Duplicate tower_code is now checked as well.
--   7.  Duplicate message was missing a space before the tower name.
--   8.  Int parameters were passed through LTRIM/RTRIM and compared to ''.
--       Replaced with numeric checks (NULL / <= 0 rejected).
--   9.  DELETE / RESTORE forced tower_name and the other fields. Now only
--       @tower_id (and the session) is mandatory for them.
--   10. UPDATE now takes all details and @tower_id from the input.
--   11. Status pre-checks added for UPDATE / DELETE / RESTORE (not found,
--       already deleted, already active, deleted tower cannot be updated).
--   12. No transaction / error handling. Added TRY...CATCH with explicit
--       BEGIN / COMMIT / ROLLBACK and XACT_ABORT ON.
--   13. Removed NOLOCK on the session read (dirty read on a security check) and
--       used UPDLOCK + HOLDLOCK on the duplicate check to stop race conditions.
--   14. updated_on was seeded with CAST(0 AS datetime) (1900-01-01). It is now
--       set to the creation time. Change to NULL if the column is nullable.
--   15. DELETE / RESTORE now also stamp updated_on.
--   16. Business errors now use plain HTTP codes (400 / 401 / 404 / 409)
--       directly. No THROW with custom 5040x error numbers.
--   17. Nested "data" / "error" were returned as escaped strings. They are
--       now wrapped in JSON_QUERY so they come back as real JSON objects.
--   Spelling  : "Declained" -> "Declined" (message reworded), "Cahnge" ->
--               "Change", "indetation" -> "indentation".
--   Normalisation (BCNF): see the recommended schema notes at the end.
--
-- 21-Sep-2026  Floors (dbo.Niv_Floors) now maintained together with the tower:
--   18. ADD    : inserts one Niv_Floors row per floor (1 .. @nof_floors) in the
--                same transaction as the tower. floor_number = 1, 2, 3 ...,
--                floor_name = 'Floor - 1', 'Floor - 2' ..., created_on =
--                GETDATE(), updated_on = CAST(0 AS DATETIME), isactive = 'A'.
--                If the floor insert fails the tower insert is rolled back.
--   19. UPDATE : floors are synced to the new @nof_floors. Floors above the new
--                count are soft-deleted (isactive = 'D'), previously deleted
--                floors within the count are re-activated, and missing floors
--                are inserted. Existing floor rows (and any renamed floor_name)
--                are never deleted or overwritten.
--   20. DELETE : all active floors of the tower are soft-deleted (isactive = 'D')
--                and updated_on is stamped, in the same transaction.
--   21. RESTORE: floors within the tower's total_floors are re-activated and any
--                missing floors are inserted. Floors that were removed earlier
--                by an UPDATE (above total_floors) stay deleted.
--   22. Status pre-check now also reads total_floors of the existing tower
--                (@current_floors), used by RESTORE.
--   23. Floor numbers are generated once into the @FloorNumbers table variable
--                (set-based, no loop) and reused by ADD / UPDATE / RESTORE.
-- =============================================================================
CREATE   PROCEDURE [dbo].[USP_Add_Society_Towers]
    @session_token VARCHAR(MAX),
    @tower_name    VARCHAR(150) = NULL,
    @tower_code    VARCHAR(15)  = NULL,
    @total_units   INT          = NULL,
    @nof_floors    INT          = NULL,
    @action        VARCHAR(100) = 'ADD',
    @tower_id      BIGINT       = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    -- -------------------------------------------------------------------------
    -- Normalise inputs
    -- -------------------------------------------------------------------------
    SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
    SET @tower_name    = LTRIM(RTRIM(ISNULL(@tower_name, '')));
    SET @tower_code    = LTRIM(RTRIM(ISNULL(@tower_code, '')));
    SET @total_units   = ISNULL(@total_units, 0);
    SET @nof_floors    = ISNULL(@nof_floors, 0);
    SET @tower_id      = ISNULL(@tower_id, 0);
    SET @action        = UPPER(LTRIM(RTRIM(ISNULL(@action, ''))));
    IF @action = 'ADD'
        SET @tower_id = 0;   -- ignored for ADD; the identity value is generated
    -- -------------------------------------------------------------------------
    -- Variables
    -- -------------------------------------------------------------------------
    DECLARE @PassPhrase     VARCHAR(100) = 'KTS';   -- TODO: move to secure configuration
    DECLARE @soc_id         BIGINT;
    DECLARE @admin_uid      BIGINT;                 -- reserved for created_by / updated_by audit columns
    DECLARE @session_expiry DATETIME;
    DECLARE @current_status CHAR(1);
    DECLARE @current_name   VARCHAR(150);
    DECLARE @current_code   VARCHAR(15);
    DECLARE @current_floors INT;                    -- total_floors stored on the tower today
    DECLARE @target_floors  INT;                    -- number of floors the tower should end up with
    DECLARE @status_text    VARCHAR(20);
    DECLARE @IsSuccess      BIT          = 0;
    DECLARE @StatusCode     INT          = 500;
    DECLARE @ErrorCode      VARCHAR(50)  = NULL;
    DECLARE @Message        VARCHAR(500) = NULL;
    DECLARE @ValidationErrors TABLE
    (
        field_name    VARCHAR(50),
        error_message VARCHAR(200)
    );
    -- Floor numbers 1..@target_floors (filled only for ADD / UPDATE / RESTORE)
    DECLARE @FloorNumbers TABLE
    (
        floor_no INT NOT NULL PRIMARY KEY
    );
    BEGIN TRY
        -- ---------------------------------------------------------------------
        -- 1. Authenticate the session (401)
        -- ---------------------------------------------------------------------
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 401;
            SET @Message    = 'Process declined! Session token is missing.';
            GOTO Finish;
        END
        SELECT TOP (1)
               @admin_uid      = admin_user_id,
               @session_expiry = expires_at,
               @soc_id         = soc_id
        FROM   dbo.Niv_Admin_Sessions
        WHERE  CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, session_token)) = @session_token
        ORDER BY expires_at DESC;
        IF @admin_uid IS NULL OR @soc_id IS NULL
        BEGIN
            SET @StatusCode = 401;
            SET @Message    = 'Process declined! Invalid session token.';
            GOTO Finish;
        END
        IF @session_expiry <= GETDATE()
        BEGIN
            SET @StatusCode = 401;
            SET @Message    = 'Process declined! Session has expired. Please log in again.';
            GOTO Finish;
        END
        -- ---------------------------------------------------------------------
        -- 2. Validate action and inputs (400)
        -- ---------------------------------------------------------------------
        IF @action NOT IN ('ADD', 'UPDATE', 'DELETE', 'RESTORE')
        BEGIN
            INSERT INTO @ValidationErrors (field_name, error_message)
            VALUES ('action', 'Invalid action. Allowed values are ADD, UPDATE, DELETE and RESTORE.');
        END
        ELSE
        BEGIN
            IF @action IN ('ADD', 'UPDATE')
            BEGIN
                IF @tower_name = ''
                    INSERT INTO @ValidationErrors (field_name, error_message)
                    VALUES ('towerName', 'Please enter the tower name.');
                IF @tower_code = ''
                    INSERT INTO @ValidationErrors (field_name, error_message)
                    VALUES ('towerCode', 'Please enter the tower code.');
                IF @total_units <= 0
                    INSERT INTO @ValidationErrors (field_name, error_message)
                    VALUES ('totalUnits', 'Please enter the total number of units (must be greater than 0).');
                IF @nof_floors <= 0
                    INSERT INTO @ValidationErrors (field_name, error_message)
                    VALUES ('totalFloors', 'Please enter the number of floors (must be greater than 0).');
            END
            IF @action IN ('UPDATE', 'DELETE', 'RESTORE') AND @tower_id <= 0
                INSERT INTO @ValidationErrors (field_name, error_message)
                VALUES ('towerId', 'Please provide a valid tower id.');
        END
        IF EXISTS (SELECT 1 FROM @ValidationErrors)
        BEGIN
            SET @StatusCode = 400;
            SET @Message    = 'Validation failed. Please correct the errors and try again.';
            GOTO Finish;
        END
        -- ---------------------------------------------------------------------
        -- 3. Perform the action inside a transaction
        --    (any GOTO Finish below is rolled back at the Finish label)
        -- ---------------------------------------------------------------------
        BEGIN TRANSACTION;
        -- 3a. Status pre-check for UPDATE / DELETE / RESTORE (404 / 409)
        IF @action IN ('UPDATE', 'DELETE', 'RESTORE')
        BEGIN
            SELECT @current_status = isactive,
                   @current_name   = tower_name,
                   @current_code   = tower_code,
                   @current_floors = total_floors
            FROM   dbo.Niv_Towers WITH (UPDLOCK, HOLDLOCK)
            WHERE  tower_id = @tower_id
              AND  soc_id   = @soc_id;
            IF @current_status IS NULL
            BEGIN
                SET @StatusCode = 404;
                SET @Message    = 'Tower not found for this society.';
                GOTO Finish;
            END
            SET @status_text = CASE @current_status
                                   WHEN 'A' THEN 'active'
                                   WHEN 'D' THEN 'deleted'
                                   ELSE 'inactive'
                               END;
            IF @action = 'UPDATE' AND @current_status <> 'A'
            BEGIN
                SET @StatusCode = 409;
                SET @Message    = 'Tower "' + @current_name + '" is ' + @status_text
                                + '. Only active towers can be updated; restore it first.';
                GOTO Finish;
            END
            IF @action = 'DELETE' AND @current_status <> 'A'
            BEGIN
                SET @StatusCode = 409;
                SET @Message    = 'Tower "' + @current_name + '" is already ' + @status_text + '.';
                GOTO Finish;
            END
            IF @action = 'RESTORE' AND @current_status <> 'D'
            BEGIN
                SET @StatusCode = 409;
                SET @Message    = 'Tower "' + @current_name + '" is ' + @status_text
                                + '. Only deleted towers can be restored.';
                GOTO Finish;
            END
            IF @action IN ('DELETE', 'RESTORE')
            BEGIN
                -- name / code are not supplied for these actions; use the stored values
                SET @tower_name = @current_name;
                SET @tower_code = @current_code;
            END
        END
        -- 3b. Duplicate check against active towers of the same society (409)
        IF @action IN ('ADD', 'UPDATE', 'RESTORE')
        BEGIN
            IF EXISTS (SELECT 1
                       FROM   dbo.Niv_Towers WITH (UPDLOCK, HOLDLOCK)
                       WHERE  soc_id     = @soc_id
                         AND  isactive   = 'A'
                         AND  tower_id  <> @tower_id
                         AND  tower_name = @tower_name)
            BEGIN
                SET @StatusCode = 409;
                SET @Message    = 'An active tower with the name "' + @tower_name + '" already exists.';
                GOTO Finish;
            END
            IF EXISTS (SELECT 1
                       FROM   dbo.Niv_Towers WITH (UPDLOCK, HOLDLOCK)
                       WHERE  soc_id     = @soc_id
                         AND  isactive   = 'A'
                         AND  tower_id  <> @tower_id
                         AND  tower_code = @tower_code)
            BEGIN
                SET @StatusCode = 409;
                SET @Message    = 'An active tower with the code "' + @tower_code + '" already exists.';
                GOTO Finish;
            END
        END
        -- 3c. Execute the requested action on the tower
        IF @action = 'ADD'
        BEGIN
            INSERT INTO dbo.Niv_Towers
                (soc_id, tower_name, tower_code, total_floors, total_units, created_on, updated_on, isactive)
            VALUES
                (@soc_id, @tower_name, @tower_code, @nof_floors, @total_units, GETDATE(), GETDATE(), 'A');
            -- Capture immediately, before any other insert
            SET @tower_id   = SCOPE_IDENTITY();
            SET @StatusCode = 201;
            SET @Message    = @tower_name + ' added successfully.';
        END
        ELSE IF @action = 'UPDATE'
        BEGIN
            UPDATE dbo.Niv_Towers
            SET    tower_name   = @tower_name,
                   tower_code   = @tower_code,
                   total_floors = @nof_floors,
                   total_units  = @total_units,
                   updated_on   = GETDATE()
            WHERE  tower_id = @tower_id
              AND  soc_id   = @soc_id
              AND  isactive = 'A';
            SET @StatusCode = 200;
            SET @Message    = 'Tower "' + @tower_name + '" updated successfully.';
        END
        ELSE IF @action = 'DELETE'
        BEGIN
            UPDATE dbo.Niv_Towers
            SET    isactive   = 'D',
                   updated_on = GETDATE()
            WHERE  tower_id = @tower_id
              AND  soc_id   = @soc_id
              AND  isactive = 'A';
            -- Soft-delete every active floor of the tower
            UPDATE dbo.Niv_Floors WITH (ROWLOCK)
            SET    isactive   = 'D',
                   updated_on = GETDATE()
            WHERE  tower_id = @tower_id
              AND  isactive = 'A';
            SET @StatusCode = 200;
            SET @Message    = 'Tower "' + @tower_name + '" deleted successfully.';
        END
        ELSE IF @action = 'RESTORE'
        BEGIN
            UPDATE dbo.Niv_Towers
            SET    isactive   = 'A',
                   updated_on = GETDATE()
            WHERE  tower_id = @tower_id
              AND  soc_id   = @soc_id
              AND  isactive = 'D';
            SET @StatusCode = 200;
            SET @Message    = 'Tower "' + @tower_name + '" restored successfully.';
        END
        -- 3d. Sync floors for ADD / UPDATE / RESTORE
        --     ADD     : creates floors 1..@nof_floors (nothing exists yet)
        --     UPDATE  : grows / shrinks the floors to the new @nof_floors
        --     RESTORE : brings back floors 1..total_floors of the tower
        --     (DELETE is handled above: all floors are soft-deleted)
        IF @action IN ('ADD', 'UPDATE', 'RESTORE')
        BEGIN
            SET @target_floors = ISNULL(CASE WHEN @action = 'RESTORE'
                                             THEN @current_floors
                                             ELSE @nof_floors
                                        END, 0);
            -- Numbers 1..@target_floors, generated set-based (no loop)
            INSERT INTO @FloorNumbers (floor_no)
            SELECT TOP (@target_floors)
                   ROW_NUMBER() OVER (ORDER BY (SELECT NULL))
            FROM   sys.all_columns a
            CROSS JOIN sys.all_columns b;
            -- (i) Floors above the target count are soft-deleted
            UPDATE dbo.Niv_Floors WITH (ROWLOCK)
            SET    isactive   = 'D',
                   updated_on = GETDATE()
            WHERE  tower_id     = @tower_id
              AND  isactive     = 'A'
              AND  floor_number > @target_floors;
            -- (ii) Previously deleted floors within the target count are re-activated
            UPDATE dbo.Niv_Floors WITH (ROWLOCK)
            SET    isactive   = 'A',
                   updated_on = GETDATE()
            WHERE  tower_id     = @tower_id
              AND  isactive     = 'D'
              AND  floor_number <= @target_floors;
            -- (iii) Floors that do not exist yet are inserted
            INSERT INTO dbo.Niv_Floors WITH (ROWLOCK)
                (tower_id, floor_number, floor_name, created_on, updated_on, isactive, soc_id)
            SELECT  @tower_id,
                    f.floor_no,
                    'Floor - ' + CAST(f.floor_no AS VARCHAR(10)),
                    GETDATE(),
                    CAST(0 AS DATETIME),
                    'A',
                    @soc_id
            FROM    @FloorNumbers f
            WHERE   NOT EXISTS (SELECT 1
                                FROM   dbo.Niv_Floors x
                                WHERE  x.tower_id     = @tower_id
                                  AND  x.floor_number = f.floor_no);
        END
        COMMIT TRANSACTION;
        SET @IsSuccess = 1;
    END TRY
    BEGIN CATCH
        -- Only genuine SQL Server errors reach this block
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @IsSuccess = 0;
        IF ERROR_NUMBER() IN (2601, 2627)
        BEGIN
            -- Unique index violation caused by a concurrent request
            SET @StatusCode = 409;
            SET @Message    = 'A tower with the same name or code already exists.';
        END
        ELSE
        BEGIN
            SET @StatusCode = 500;
            SET @Message    = 'An unexpected error occurred. Please try again later.';
            -- TODO: write ERROR_NUMBER(), ERROR_MESSAGE(), ERROR_LINE() and
            --       ERROR_PROCEDURE() to the application error log table.
        END
    END CATCH
    -- -------------------------------------------------------------------------
    -- 4. JSON response
    -- -------------------------------------------------------------------------
    Finish:
    -- Any early exit (validation, status or duplicate failure) rolls back here
    IF XACT_STATE() <> 0
        ROLLBACK TRANSACTION;
    SET @ErrorCode = CASE
                         WHEN @IsSuccess = 1      THEN NULL
                         WHEN @StatusCode = 400   THEN 'VALIDATION_ERROR'
                         WHEN @StatusCode = 401   THEN 'UNAUTHORIZED'
                         WHEN @StatusCode = 404   THEN 'TOWER_NOT_FOUND'
                         WHEN @StatusCode = 409   THEN 'CONFLICT'
                         ELSE 'INTERNAL_SERVER_ERROR'
                     END;
    SELECT
        @IsSuccess  AS [success],
        @StatusCode AS [statusCode],
        @Message    AS [message],
        --JSON_QUERY((
        --    SELECT t.tower_id      AS towerId,
        --           t.tower_name    AS towerName,
        --           t.tower_code    AS towerCode,
        --           t.total_floors  AS totalFloors,
        --           t.total_units   AS totalUnits,
        --           CASE t.isactive
        --               WHEN 'A' THEN 'ACTIVE'
        --               WHEN 'D' THEN 'DELETED'
        --               ELSE 'INACTIVE'
        --           END             AS [status]
        --    FROM   dbo.Niv_Towers t
        --    WHERE  @IsSuccess = 1
        --      AND  t.tower_id = @tower_id
        --      AND  t.soc_id   = @soc_id
        --    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        --)) AS [data],
        JSON_QUERY((
            SELECT @ErrorCode AS code,
                   JSON_QUERY((
                       SELECT v.field_name    AS field,
                              v.error_message AS [message]
                       FROM   @ValidationErrors v
                       FOR JSON PATH
                   )) AS details
            WHERE  @IsSuccess = 0
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        )) AS [error],
        CONVERT(VARCHAR(23), SYSUTCDATETIME(), 126) + 'Z' AS [timestamp]
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES;
END
GO
