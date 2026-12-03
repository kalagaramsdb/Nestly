/****** Object:  StoredProcedure [dbo].[USP_Allocate_Parking_Slot]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:        Venkata Ramana
-- Created:       Venkata Ramana
-- Create date:   2026-10-12
-- Modified:      Venkata Ramana
-- Modified:      2026-11-05
-- Description:   Allocates a parking slot from a parking zone to a resident
--                and returns the outcome as a JSON document.
--                The vehicle is not part of the allocation request; the
--                allocation record is stored with vehicle_id = NULL.
--
--                Processing steps:
--                  1. Normalize and validate the input parameters.
--                  2. Authenticate the admin session (token, expiry, society access).
--                  3. Validate society, tower, unit, resident and zone
--                     (zone name and parking level are read here, before the
--                     transaction, so nothing can fail after the COMMIT).
--                  4. Inside one transaction:
--                       a. Lock and pick the first available slot of the zone.
--                       b. Insert the allocation record (vehicle_id = NULL).
--                       c. Mark the slot as occupied ('O').
--                       d. Mark the zone as occupied ('O') when no free slot is left.
--                       e. Write the success audit entry (Niv_Admin_Audit_Logs).
--                  5. Build the success message and data payload.
--                  6. Return the JSON response envelope.
--                  On any unexpected failure the CATCH block rolls back the
--                  transaction, writes a row to Niv_Error_Log and returns a
--                  generic 500 response carrying a trace id.
--
--                Allocation type rules:
--                  O (Owned)   : no monthly fee, no start / end date.
--                  V (Visitor) : no monthly fee, end date required.
--                  R (Rented)  : monthly fee greater than 0, end date required.
--
--                Normalization (BCNF-style):
--                  - Each fact is validated against the one table that owns it
--                    (society -> Niv_Society_Registrations, tower -> Niv_Towers,
--                    unit -> Niv_Units, resident -> Niv_Residents,
--                    zone / slot -> parking tables).
--                  - society_id and tower_id are dependent on the unit and the
--                    zone, so they are only accepted after being verified
--                    against those keys; mismatches are rejected.
--                  - The allocation row stores keys and allocation facts only;
--                    derived values (slot number, society name) are not stored.
--                  - Allocation type rules live in one place (Step 1) and are
--                    not repeated elsewhere.
--                  - Audit and error details are stored in their own tables
--                    (Niv_Admin_Audit_Logs, Niv_Error_Log), not in the
--                    allocation row.
--
-- Parameters:
--                @session_token    VARCHAR(MAX)  Admin session token (required)
--                @parking_zone_id  BIGINT        Parking zone to allocate from (required)
--                @society_id       BIGINT        Society (required)
--                @tower_id         BIGINT        Tower (required)
--                @unit_id          BIGINT        Unit / apartment (required)
--                @resident_id      BIGINT        Resident (required)
--                @allocation_type  VARCHAR(20)   O, R or V (required)
--                @monthly_fee      BIGINT        Monthly fee (R only, default 0)
--                @start_date       DATETIME      Start date (R, V; defaults to now)
--                @end_date         DATETIME      End date (R, V required)
--                @ip_address       VARCHAR(45)   Caller IP address, for the audit log (optional)
--                @user_agent       VARCHAR(MAX)  Caller user agent, for the audit log (optional)
--
-- Returns:       Single row, single column [response] holding JSON.
--
--                Success (statusCode 201):
--                {
--                  "status": "success",
--                  "statusCode": 201,
--                  "message": "Parking is allocated at Zone A in B1.",
--                  "data": {
--                    "slotNumber": "A-01",
--                    "slotType": "Car"
--                  }
--                }
--
--                Error:
--                {
--                  "status": "error",
--                  "statusCode": 409,
--                  "message": "Parking zone is already occupied.",
--                  "data": null,
--                  "error": { "code": "PARKING_ZONE_OCCUPIED", "traceId": null }
--                }
--
--                Unexpected error (traceId matches Niv_Error_Log.trace_id):
--                {
--                  "status": "error",
--                  "statusCode": 500,
--                  "message": "An unexpected error occurred. Please try again later.",
--                  "data": null,
--                  "error": { "code": "INTERNAL_ERROR", "traceId": "6F9619FF-8B86-D011-B42D-00C04FC964FF" }
--                }
--
--                HTTP status codes used:
--                  201  Created                  Allocation created
--                  400  Bad Request              Missing / invalid input
--                  401  Unauthorized             Token missing, invalid or expired
--                  403  Forbidden                Admin not allowed for this society
--                  404  Not Found                Society, tower, unit, resident
--                                                or zone not found
--                  409  Conflict                 Zone full, slot taken
--                  500  Internal Server Error    Unexpected failure
--
-- Usage:
--                EXEC dbo.USP_Allocate_Parking_Slot
--                     @session_token   = 'abc123',
--                     @parking_zone_id = 12,
--                     @society_id      = 101,
--                     @tower_id        = 5,
--                     @unit_id         = 77,
--                     @resident_id     = 310,
--                     @allocation_type = 'R',
--                     @monthly_fee     = 1500,
--                     @start_date      = '2026-10-12',
--                     @end_date        = '2027-10-11',
--                     @ip_address      = '203.0.113.10',
--                     @user_agent      = 'Mozilla/5.0';
--
-- Notes:
--                - Requires SQL Server 2016 SP1 or later (CREATE OR ALTER, FOR JSON).
--                - The zone is a group of slots. The first free slot (by slot
--                  number) is allocated; the zone becomes 'O' only when all of
--                  its slots are occupied.
--                - Admin 21 is treated as the super admin (as in
--                  FN_Society_Parking_Slots_Get) and may allocate in any society.
--                  Other admins may only allocate in the society of their session.
--                - Internal error details are never returned to the caller.
--                  They are stored in Niv_Error_Log; the caller receives only
--                  a trace id that support can use to find the row.
--                - The success audit row is written inside the allocation
--                  transaction, so the allocation and its audit entry are
--                  committed or rolled back together.
--                - Niv_Admin_Audit_Logs: admin_audit_log_id is an identity
--                  column and is not supplied. old_value_json is NULL because
--                  an allocation is a new record.
--                - Niv_Error_Log: error_log_id is an identity column and is
--                  not supplied. The row is written after the ROLLBACK so it
--                  survives the failed transaction.
--                - The allocation row stores vehicle_id = NULL (no vehicle is
--                  supplied). The column must allow NULL, or any foreign key
--                  on vehicle_id must permit it.
--                - Because no vehicle is supplied, the "one active allocation
--                  per vehicle" rule no longer applies.
--
-- Change Log:
-- ---------------------------------------------------------------------------
-- Date          Author            Description
-- ---------------------------------------------------------------------------
-- 2026-10-12    Venkata Ramana    Initial version
-- 2026-10-12    Venkata Ramana    Bug fixes and standards (structured
--                                 validation, zone / slot handling, date
--                                 rules, session society check, locking,
--                                 TRY / CATCH, HTTP status codes, JSON envelope).
-- 2026-10-12    Venkata Ramana    Success message now reads
--                                 "Parking is allocated at <zone name> in
--                                 <parking level>".
-- 2026-10-12    Venkata Ramana    Added data object (slotNumber, slotType) to
--                                 the success response.
-- 2026-10-12    Venkata Ramana    Vehicle removed from the procedure (parameter,
--                                 lookups, owner mismatch check and duplicate
--                                 vehicle allocation check removed).
-- 2026-10-12    Venkata Ramana    Removed the extra zone UPDATE in step 4c that
--                                 marked the zone 'O' after the first
--                                 allocation and broke the @@ROWCOUNT check.
-- 2026-11-05    Venkata Ramana    - Added success audit logging to
--                                   Niv_Admin_Audit_Logs (inside the
--                                   transaction, step 4e).
--                                 - Added error logging to Niv_Error_Log in the
--                                   CATCH block (after the rollback).
--                                 - Removed the TEMPORARY DEBUG message that
--                                   exposed internal error details; the 500
--                                   response is now generic and carries a
--                                   trace id (error.traceId).
--                                 - Added optional @ip_address and @user_agent
--                                   parameters for the audit log.
--                                 - Moved the zone name / parking level lookup
--                                   before the transaction so a failure after
--                                   COMMIT can no longer return a 500 for a
--                                   successful allocation.
--                                 - Removed NOLOCK from the free slot check in
--                                   step 4d so the count is accurate inside
--                                   the transaction.
--                                 - Corrected header comments: the allocation
--                                   stores vehicle_id = NULL (not 0).
--                                 - Added the dbo schema prefix to all tables.
-- ---------------------------------------------------------------------------
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Allocate_Parking_Slot]
(
    @session_token   VARCHAR(MAX),
    @parking_zone_id BIGINT,
    @society_id      BIGINT,
    @tower_id        BIGINT,
    @unit_id         BIGINT,
    @resident_id     BIGINT,
    @allocation_type VARCHAR(20),
    @monthly_fee     BIGINT       = 0,
    @start_date      DATETIME     = NULL,
    @end_date        DATETIME     = NULL,
    @ip_address      VARCHAR(45)  = NULL,
    @user_agent      VARCHAR(MAX) = NULL
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;      -- Roll back the transaction automatically on runtime errors
    -- -----------------------------------------------------------------
    -- Variable declarations
    -- -----------------------------------------------------------------
    DECLARE @pass_phrase         VARCHAR(100)     = 'KTS';  -- Passphrase for encrypted columns
    DECLARE @super_admin_id      BIGINT           = 21;     -- Admin with access to all societies
    -- Response
    DECLARE @status_code         INT              = NULL;   -- HTTP status code
    DECLARE @error_code          VARCHAR(50)      = NULL;   -- Machine readable error code
    DECLARE @error_trace_id      UNIQUEIDENTIFIER = NULL;   -- Trace id returned for 500 errors
    DECLARE @message             VARCHAR(500)     = NULL;   -- Human readable message
    DECLARE @data                NVARCHAR(MAX)    = NULL;   -- JSON payload on success
    DECLARE @response            NVARCHAR(MAX)    = NULL;   -- Final JSON envelope
    -- Session
    DECLARE @admin_user_id       BIGINT           = NULL;   -- Logged-in admin
    DECLARE @session_society_id  BIGINT           = NULL;   -- Society of the logged-in admin
    DECLARE @session_expiry      DATETIME         = NULL;   -- Session expiry time
    -- Lookups
    DECLARE @society_name        VARCHAR(500)     = NULL;   -- Decrypted society name
    DECLARE @society_found       BIT              = 0;
    DECLARE @zone_status         VARCHAR(10)      = NULL;   -- Status of the parking zone
    DECLARE @zone_name           VARCHAR(200)     = NULL;   -- Parking zone name (for the success message)
    DECLARE @parking_level       VARCHAR(100)     = NULL;   -- Parking level of the zone (for the success message)
    DECLARE @slot_id             BIGINT           = NULL;   -- Slot picked for allocation
    DECLARE @slot_number         VARCHAR(50)      = NULL;   -- Number of the allocated slot
    DECLARE @slot_type           VARCHAR(100)     = NULL;   -- Type of the allocated slot
    DECLARE @allocation_id       BIGINT           = NULL;   -- New allocation id
    -- Audit
    DECLARE @audit_new_value     NVARCHAR(MAX)    = NULL;   -- New allocation as JSON (audit log)
    -- Error logging
    DECLARE @err_number          INT              = NULL;
    DECLARE @err_message         NVARCHAR(4000)   = NULL;
    DECLARE @err_line            INT              = NULL;
    DECLARE @procedure_name      NVARCHAR(400)    = QUOTENAME(OBJECT_SCHEMA_NAME(@@PROCID))
                                                  + N'.' + QUOTENAME(OBJECT_NAME(@@PROCID));
    BEGIN TRY
        -- -----------------------------------------------------------------
        -- Step 1: Normalize and validate input
        -- -----------------------------------------------------------------
        SET @session_token   = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @allocation_type = UPPER(LTRIM(RTRIM(ISNULL(@allocation_type, ''))));
        SET @parking_zone_id = ISNULL(@parking_zone_id, 0);
        SET @society_id      = ISNULL(@society_id, 0);
        SET @tower_id        = ISNULL(@tower_id, 0);
        SET @unit_id         = ISNULL(@unit_id, 0);
        SET @resident_id     = ISNULL(@resident_id, 0);
        SET @monthly_fee     = ISNULL(@monthly_fee, 0);
        IF @session_token = ''
        BEGIN
            SET @status_code = 401;
            SET @error_code  = 'SESSION_TOKEN_MISSING';
            SET @message     = 'Process declined! Session token is missing.';
            GOTO Finish;
        END
        IF @parking_zone_id = 0
        BEGIN
            SET @status_code = 400;
            SET @error_code  = 'PARKING_ZONE_MISSING';
            SET @message     = 'Please provide the parking zone details.';
            GOTO Finish;
        END
        IF @society_id = 0
        BEGIN
            SET @status_code = 400;
            SET @error_code  = 'SOCIETY_ID_MISSING';
            SET @message     = 'Please provide the society details.';
            GOTO Finish;
        END
        IF @tower_id = 0
        BEGIN
            SET @status_code = 400;
            SET @error_code  = 'TOWER_ID_MISSING';
            SET @message     = 'Please provide the tower details.';
            GOTO Finish;
        END
        IF @unit_id = 0
        BEGIN
            SET @status_code = 400;
            SET @error_code  = 'UNIT_ID_MISSING';
            SET @message     = 'Please provide the unit details.';
            GOTO Finish;
        END
        IF @resident_id = 0
        BEGIN
            SET @status_code = 400;
            SET @error_code  = 'RESIDENT_ID_MISSING';
            SET @message     = 'Please provide the resident details.';
            GOTO Finish;
        END
        -- Allowed codes: O = Owned, R = Rented, V = Visitor.
        -- 'Reserved' shares the code 'R' with Rented, so it is not accepted
        -- until it is given a distinct code.
        IF @allocation_type NOT IN ('O', 'R', 'V')
        BEGIN
            SET @status_code = 400;
            SET @error_code  = 'ALLOCATION_TYPE_INVALID';
            SET @message     = 'Allocation type must be O (Owned), R (Rented) or V (Visitor).';
            GOTO Finish;
        END
        IF @monthly_fee < 0
        BEGIN
            SET @status_code = 400;
            SET @error_code  = 'MONTHLY_FEE_INVALID';
            SET @message     = 'Monthly fee cannot be negative.';
            GOTO Finish;
        END
        -- Apply the allocation type rules (single place for all rules)
        IF @allocation_type = 'O'
        BEGIN
            -- Owned: no fee and no date range
            SET @monthly_fee = 0;
            SET @start_date  = NULL;
            SET @end_date    = NULL;
        END
        ELSE
        BEGIN
            -- Visitor and Rented: date range applies
            SET @start_date = ISNULL(@start_date, GETDATE());
            IF @end_date IS NULL OR @end_date < @start_date
            BEGIN
                SET @status_code = 400;
                SET @error_code  = 'DATE_RANGE_INVALID';
                SET @message     = 'End date is required and cannot be earlier than the start date.';
                GOTO Finish;
            END
            IF @allocation_type = 'V'
                SET @monthly_fee = 0;       -- Visitor: no fee
            IF @allocation_type = 'R' AND @monthly_fee = 0
            BEGIN
                SET @status_code = 400;
                SET @error_code  = 'MONTHLY_FEE_INVALID';
                SET @message     = 'Monthly fee is required for a rented allocation.';
                GOTO Finish;
            END
        END
        -- -----------------------------------------------------------------
        -- Step 2: Authenticate the admin session
        -- -----------------------------------------------------------------
        SELECT TOP (1)
               @admin_user_id      = admin_user_id,
               @session_expiry     = expires_at,
               @session_society_id = soc_id
        FROM   dbo.Niv_Admin_Sessions WITH (NOLOCK)
        WHERE  CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@pass_phrase, session_token)) = @session_token
        ORDER BY expires_at DESC;
        IF @admin_user_id IS NULL
           OR (@admin_user_id <> @super_admin_id AND ISNULL(@session_society_id, 0) <= 0)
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
        -- Non-super admins may only work in the society of their session
        IF @admin_user_id <> @super_admin_id AND @session_society_id <> @society_id
        BEGIN
            SET @status_code = 403;
            SET @error_code  = 'ACCESS_FORBIDDEN';
            SET @message     = 'Process declined! You do not have access to this society.';
            GOTO Finish;
        END
        -- -----------------------------------------------------------------
        -- Step 3: Validate the master data
        -- -----------------------------------------------------------------
        -- Society (name is read once and reused in the messages below)
        SELECT @society_name  = ISNULL(CONVERT(VARCHAR(500), DECRYPTBYPASSPHRASE(@pass_phrase, society_name)), ''),
               @society_found = 1
        FROM   dbo.Niv_Society_Registrations WITH (NOLOCK)
        WHERE  soc_id           = @society_id
          AND  isactive         = 'A'
          AND  IsMobileVerified = 'Y'
          AND  IsMailVerified   = 'Y';
        IF @society_found = 0
        BEGIN
            SET @status_code = 404;
            SET @error_code  = 'SOCIETY_NOT_FOUND';
            SET @message     = 'Society not found.';
            GOTO Finish;
        END
        -- Tower
        IF NOT EXISTS
        (
            SELECT 1
            FROM   dbo.Niv_Towers WITH (NOLOCK)
            WHERE  soc_id   = @society_id
              AND  tower_id = @tower_id
              AND  isactive = 'A'
        )
        BEGIN
            SET @status_code = 404;
            SET @error_code  = 'TOWER_NOT_FOUND';
            SET @message     = 'Tower not found in ' + @society_name + '.';
            GOTO Finish;
        END
        -- Unit
        IF NOT EXISTS
        (
            SELECT 1
            FROM   dbo.Niv_Units WITH (NOLOCK)
            WHERE  units_id = @unit_id
              AND  soc_id   = @society_id
              AND  tower_id = @tower_id
              AND  status   = 'A'
        )
        BEGIN
            SET @status_code = 404;
            SET @error_code  = 'UNIT_NOT_FOUND';
            SET @message     = 'Apartment details not found in ' + @society_name + '.';
            GOTO Finish;
        END
        -- Resident
        IF NOT EXISTS
        (
            SELECT 1
            FROM   dbo.Niv_Residents WITH (NOLOCK)
            WHERE  residents_id = @resident_id
              AND  soc_id       = @society_id
              AND  is_active    = 'A'
        )
        BEGIN
            SET @status_code = 404;
            SET @error_code  = 'RESIDENT_NOT_FOUND';
            SET @message     = 'Resident details not found in ' + @society_name + '.';
            GOTO Finish;
        END
        -- Parking zone (fetched without a status filter so that an occupied
        -- zone can be told apart from a missing one). The zone name and
        -- parking level are read here for the success message, so no lookup
        -- is needed after the transaction has been committed.
        SELECT @zone_status   = status,
               @zone_name     = CONVERT(VARCHAR(200), name),
               @parking_level = CONVERT(VARCHAR(100), parking_level)
        FROM   dbo.Niv_Operations_Parking_Zones WITH (NOLOCK)
        WHERE  parking_zone = @parking_zone_id
          AND  society_id   = @society_id
          AND  tower_id     = @tower_id
          AND  status IN ('A', 'O');
        IF @zone_status IS NULL
        BEGIN
            SET @status_code = 404;
            SET @error_code  = 'PARKING_ZONE_NOT_FOUND';
            SET @message     = 'Parking zone not found in society.';
            GOTO Finish;
        END
        IF @zone_status = 'O'
        BEGIN
            SET @status_code = 409;
            SET @error_code  = 'PARKING_ZONE_OCCUPIED';
            SET @message     = 'Parking zone is already occupied.';
            GOTO Finish;
        END
        -- -----------------------------------------------------------------
        -- Step 4: Allocate the slot (single transaction)
        -- -----------------------------------------------------------------
        BEGIN TRANSACTION;
            -- 4a. Lock and pick the first available slot of the zone
            SELECT TOP (1)
                   @slot_id     = s.parking_slot_id,
                   @slot_number = s.slot_number,
                   @slot_type   = s.slot_type
            FROM   dbo.Niv_Operations_Parking_Slots s WITH (UPDLOCK, HOLDLOCK)
            WHERE  s.zone_id = @parking_zone_id
              AND  s.status  = 'A'
            ORDER BY s.slot_number;
            IF @slot_id IS NULL
            BEGIN
                ROLLBACK TRANSACTION;
                SET @status_code = 409;
                SET @error_code  = 'PARKING_SLOT_UNAVAILABLE';
                SET @message     = 'No parking slot is available in the selected zone.';
                GOTO Finish;
            END
            -- 4b. Create the allocation (vehicle_id is stored as NULL)
            INSERT INTO dbo.Niv_Operations_Parking_Allocations WITH (ROWLOCK)
            (
                slot_id,
                society_id,
                unit_id,
                resident_id,
                vehicle_id,
                allocation_type,
                start_date,
                end_date,
                monthly_fee,
                status
            )
            VALUES
            (
                @slot_id,
                @society_id,
                @unit_id,
                @resident_id,
                NULL,               -- no vehicle supplied
                @allocation_type,
                @start_date,
                @end_date,
                @monthly_fee,
                'A'
            );
            SET @allocation_id = SCOPE_IDENTITY();
            -- 4c. Mark the allocated slot as occupied
            UPDATE dbo.Niv_Operations_Parking_Slots WITH (ROWLOCK)
            SET    status          = 'O'
            WHERE  parking_slot_id = @slot_id
              AND  status          = 'A';
            IF @@ROWCOUNT <> 1
            BEGIN
                ROLLBACK TRANSACTION;
                SET @status_code = 409;
                SET @error_code  = 'PARKING_SLOT_UNAVAILABLE';
                SET @message     = 'The parking slot was taken by another request. Please try again.';
                GOTO Finish;
            END
            -- 4d. Mark the zone as occupied only when no free slot is left.
            --     No NOLOCK here: the count must include the change made in 4c.
            IF NOT EXISTS
            (
                SELECT 1
                FROM   dbo.Niv_Operations_Parking_Slots
                WHERE  zone_id = @parking_zone_id
                  AND  status  = 'A'
            )
            BEGIN
                UPDATE dbo.Niv_Operations_Parking_Zones WITH (ROWLOCK)
                SET    status       = 'O'
                WHERE  parking_zone = @parking_zone_id
                  AND  status       = 'A';
                SET @zone_status = 'O';
            END
            -- 4e. Success audit entry (same transaction as the allocation)
            SET @audit_new_value =
            (
                SELECT
                    @allocation_id      AS allocationId,
                    @parking_zone_id    AS parkingZoneId,
                    @slot_id            AS slotId,
                    @slot_number        AS slotNumber,
                    @society_id         AS societyId,
                    @tower_id           AS towerId,
                    @unit_id            AS unitId,
                    @resident_id        AS residentId,
                    @allocation_type    AS allocationType,
                    @monthly_fee        AS monthlyFee,
                    @start_date         AS startDate,
                    @end_date           AS endDate,
                    'A'                 AS [status]
                FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
            );
            INSERT INTO dbo.Niv_Admin_Audit_Logs
            (
                admin_user_id,
                society_id,
                action,
                module_name,
                entity_type,
                entity_id,
                old_value_json,
                new_value_json,
                ip_address,
                user_agent,
                created_at
            )
            VALUES
            (
                @admin_user_id,
                @society_id,
                'ALLOCATE',
                'Parking',
                'PARKING_ALLOCATION',
                @allocation_id,
                NULL,               -- new record, no previous value
                @audit_new_value,
                @ip_address,
                @user_agent,
                GETDATE()
            );
        COMMIT TRANSACTION;
        -- -----------------------------------------------------------------
        -- Step 5: Prepare the success message and payload
        -- -----------------------------------------------------------------
        -- Payload: slot number and type captured while the slot was locked (4a)
        SET @data =
        (
            SELECT
                @slot_number AS slotNumber,
                @slot_type   AS slotType
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
        -- Success message: "Parking is allocated at <zone name> in <parking level>"
        SET @status_code = 201;
        SET @message     = 'Parking is allocated at ' + ISNULL(@zone_name, '')
                         + ' in ' + ISNULL(@parking_level, '') + '.';
    END TRY
    BEGIN CATCH
        -- Capture the error details first; they are reset by the next statement
        SET @err_number  = ERROR_NUMBER();
        SET @err_message = ERROR_MESSAGE();
        SET @err_line    = ERROR_LINE();
        -- Roll back before logging so the log row is not undone with the transaction
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @error_trace_id = NEWID();
        -- Log the error. A failure while logging must never hide the 500 response.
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
                @error_trace_id,
                @procedure_name,
                @err_number,
                @err_message,
                @err_line,
                GETDATE()
            );
        END TRY
        BEGIN CATCH
            -- Logging failed; nothing more can be done here
        END CATCH
        SET @status_code = 500;
        SET @error_code  = 'INTERNAL_ERROR';
        SET @message     = 'An unexpected error occurred. Please try again later.';
        SET @data        = NULL;
    END CATCH
    -- -----------------------------------------------------------------
    -- Build the JSON response envelope
    -- -----------------------------------------------------------------
Finish:
    IF @status_code BETWEEN 200 AND 299
    BEGIN
        SET @response =
        (
            SELECT
                'success'               AS [status],
                @status_code            AS [statusCode],
                @message                AS [message],
                JSON_QUERY(@data)       AS [data]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER
        );
    END
    ELSE
    BEGIN
        SET @response =
        (
            SELECT
                'error'                                 AS [status],
                ISNULL(@status_code, 500)               AS [statusCode],
                @message                                AS [message],
                NULL                                    AS [data],
                ISNULL(@error_code, 'INTERNAL_ERROR')   AS [error.code],
                @error_trace_id                         AS [error.traceId]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    SELECT @response AS [response];
END
GO
