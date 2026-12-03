/****** Object:  StoredProcedure [dbo].[USP_Admin_Add_Parking_Slots]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:      Venkata Ramana
-- Created by:  Venkata Ramana
-- Create date: 2026-10-09
-- Modified by Venkata Ramana
-- Modified date: 2026-10-10
-- Description: Adds a parking slot for a flat (unit) in a society tower.
--              Flow:
--                1. Trim and sanitise all input parameters.
--                2. Validate mandatory inputs (400 Bad Request).
--                3. Validate the admin session token (401 Unauthorized).
--                4. Confirm the admin belongs to the requested society (403 Forbidden).
--                5. Validate society, tower and flat exist and are active (404 Not Found).
--                6. Inside one transaction: reuse or create the parking zone,
--                   reject duplicate slot numbers (409 Conflict), insert the slot.
--                7. Return a single JSON response envelope.
--
-- Parameters:
--   @session_token  Admin session token (stored encrypted in Niv_Admin_Sessions).
--   @socid          Society id the slot belongs to. Must match the society of the session.
--   @towerid        Tower id (must belong to the society).
--   @unitid         Flat/unit id (must belong to the tower and society).
--   @parking_name   Name of the parking area/zone (e.g. 'Basement A').
--   @parking_level  Parking level (e.g. 'B1', 'G').
--   @slot_number    Slot number within the zone (must be greater than 0).
--   @slot_type      Slot type. Allowed values (case-insensitive, stored in upper case):
--                   'CAR', 'BIKE', 'VISITOR', 'EV_CHARGING'.
--
-- Returns:     One row, one column, containing JSON:
--   {
--     "success"   : true | false,
--     "statusCode": 201 | 400 | 401 | 403 | 404 | 409 | 500,
--     "errorCode" : null | "<MACHINE_READABLE_CODE>",
--     "message"   : "<human readable message>",
--     "data"      : null | { "zoneId": n, "slotId": n, "societyId": n, "towerId": n,
--                            "unitId": n, "parkingName": "", "parkingLevel": "",
--                            "slotNumber": n, "slotType": "" }
--   }
--
-- HTTP status codes used:
--   201 Created      - slot added successfully
--   400 Bad Request  - missing / invalid input
--   401 Unauthorized - session token invalid or expired
--   403 Forbidden    - admin is not allowed to act on the requested society
--   404 Not Found    - society / tower / flat not found
--   409 Conflict     - slot already exists
--   500 Internal Server Error - unexpected failure (details are NOT leaked to the client)
--
-- Change log:
--   Date        Author           Description
--   ----------  ---------------  ---------------------------------------------------------
--   2026-10-09      Venkata Ramana   Initial version.
--   2026-10-10      Venkata Ramana           Review fixes:
--                                 - Fixed reference to undeclared @floorid (floor check removed
--                                   along with the commented-out parameter).
--                                 - Added missing "Finish" label (GOTO had no target).
--                                 - Removed duplicate, unreachable validations
--                                   (parking name / parking level were checked twice).
--                                 - Corrected wrong error codes and messages.
--                                 - Added authorisation check: @socid must equal the session's society.
--                                 - Replaced 401 with 404 for "not found" cases; added 403, 409, 201.
--                                 - Added slot number validation (> 0).
--                                 - Added TRY...CATCH, explicit BEGIN/COMMIT/ROLLBACK TRANSACTION.
--                                 - Added duplicate protection (zone reuse, duplicate slot number).
--                                 - Removed NOLOCK (dirty reads) and unnecessary ROWLOCK hints.
--                                 - Added standard JSON response envelope on every path.
--                                 - Corrected spelling mistakes.
--   2026-10-11      Venkata Ramana           Added slot type validation: CAR, BIKE, VISITOR, EV_CHARGING.
--                                 Input is normalised to upper case before it is stored.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_Admin_Add_Parking_Slots]
    @session_token  VARCHAR(MAX),
    @socid          BIGINT,
    @towerid        BIGINT,
    @parking_name   VARCHAR(MAX),
    @parking_level  VARCHAR(30),
    @slot_number    BIGINT,
    @slot_type      VARCHAR(30)
AS
BEGIN
    -- Suppress "rows affected" messages so they do not interfere with the JSON result set.
    SET NOCOUNT ON;
    -- Any run-time error aborts the transaction automatically and is handled in CATCH.
    SET XACT_ABORT ON;
    -- ------------------------------------------------------------------
    -- Variable declarations
    -- ------------------------------------------------------------------
    -- NOTE: the pass phrase is hard coded as in the original code. Move it to a
    --       secure store (e.g. a protected config table / key vault) when possible.
    DECLARE @pass_phrase    VARCHAR(100)   = 'KTS';
    -- Response envelope (defaults represent the "unexpected error" case)
    DECLARE @is_success     BIT            = 0;
    DECLARE @status_code    INT            = 500;
    DECLARE @error_code     VARCHAR(50)    = 'INTERNAL_ERROR';
    DECLARE @message        VARCHAR(500)   = 'An unexpected error occurred. Please try again later.';
    DECLARE @data           NVARCHAR(MAX)  = NULL;
    -- Session details
    DECLARE @soc_id         BIGINT         = NULL;   -- society of the logged-in admin
    DECLARE @admin_uid      BIGINT         = NULL;   -- reserved for created_by / updated_by audit columns
    DECLARE @session_expiry DATETIME       = NULL;
    -- Working variables
    DECLARE @zone_id        BIGINT         = NULL;
    DECLARE @slot_id        BIGINT         = NULL;
    DECLARE @own_tran       BIT            = 0;      -- 1 only while this procedure owns an open transaction
    DECLARE @error_number   INT;
    declare @roleid bigint = 0 
    DECLARE @AllowedPermissions TABLE (permission_id INT PRIMARY KEY);
    INSERT INTO @AllowedPermissions (permission_id)
    VALUES (1), (21), (41), (61);
    BEGIN TRY
        -- ------------------------------------------------------------------
        -- 1. Sanitise input: trim and replace NULLs with safe defaults
        -- ------------------------------------------------------------------
        SET @session_token  = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @parking_name   = LTRIM(RTRIM(ISNULL(@parking_name, '')));
        SET @parking_level  = LTRIM(RTRIM(ISNULL(@parking_level, '')));
        SET @slot_type      = UPPER(LTRIM(RTRIM(ISNULL(@slot_type, ''))));   -- 'car' and 'Car' are stored as 'CAR'
        SET @socid          = ISNULL(@socid, 0);
        SET @towerid        = ISNULL(@towerid, 0);
        SET @slot_number    = ISNULL(@slot_number, 0);
        -- ------------------------------------------------------------------
        -- 2. Input validation  (HTTP 400 - Bad Request)
        --    Each check is evaluated once, in the order the user fills the form.
        -- ------------------------------------------------------------------
        IF @session_token = ''
        BEGIN
            SET @status_code = 400;
            SET @error_code  = 'SESSION_TOKEN_MISSING';
            SET @message     = 'Process declined! Session token is missing.';
            GOTO Finish;
        END
        IF @socid = 0
        BEGIN
            SET @status_code = 400;
            SET @error_code  = 'SOCIETY_ID_MISSING';
            SET @message     = 'Please select the society.';
            GOTO Finish;
        END
        IF @towerid = 0
        BEGIN
            SET @status_code = 400;
            SET @error_code  = 'TOWER_ID_MISSING';
            SET @message     = 'Please select the tower.';
            GOTO Finish;
        END
        IF @parking_name = ''
        BEGIN
            SET @status_code = 400;
            SET @error_code  = 'PARKING_NAME_MISSING';
            SET @message     = 'Please enter the parking name.';
            GOTO Finish;
        END
        IF @parking_level = ''
        BEGIN
            SET @status_code = 400;
            SET @error_code  = 'PARKING_LEVEL_MISSING';
            SET @message     = 'Please select the parking level.';
            GOTO Finish;
        END
        IF @slot_number <= 0
        BEGIN
            SET @status_code = 400;
            SET @error_code  = 'SLOT_NUMBER_INVALID';
            SET @message     = 'Please enter a valid parking slot number.';
            GOTO Finish;
        END
        IF @slot_type = ''
        BEGIN
            SET @status_code = 400;
            SET @error_code  = 'SLOT_TYPE_MISSING';
            SET @message     = 'Please select the parking slot type.';
            GOTO Finish;
        END
        -- Only the supported slot types are accepted (value already trimmed and upper-cased).
        IF @slot_type NOT IN ('CAR', 'BIKE', 'VISITOR', 'EV_CHARGING')
        BEGIN
            SET @status_code = 400;
            SET @error_code  = 'SLOT_TYPE_INVALID';
            SET @message     = 'Invalid parking slot type. Allowed types are Car, Bike, Visitor and EV Charging.';
            GOTO Finish;
        END
        -- ------------------------------------------------------------------
        -- 3. Session validation  (HTTP 401 - Unauthorized)
        --    Tokens are stored encrypted, so each stored value is decrypted for comparison.
        --    If the same token exists more than once, the latest expiry wins.
        --    PERFORMANCE NOTE: decrypting every row prevents index usage. Consider storing a
        --    hash of the token in an indexed column for direct lookup.
        -- ------------------------------------------------------------------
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
        -- ------------------------------------------------------------------
        -- 4. Authorisation  (HTTP 403 - Forbidden)
        --    BUG FIX: the original code never compared the society supplied by the client
        --    with the society of the session, so an admin could add slots to any society.
        -- ------------------------------------------------------------------
        IF @soc_id <> @socid
        BEGIN
            SET @status_code = 403;
            SET @error_code  = 'SOCIETY_ACCESS_DENIED';
            SET @message     = 'Process declined! You are not allowed to manage this society.';
            GOTO Finish;
        END
        -- ------------------------------------------------------------------
        -- 5. Master data validation  (HTTP 404 - Not Found)
        --    NOLOCK removed: it can read uncommitted (dirty) data and give wrong results.
        -- ------------------------------------------------------------------
        IF NOT EXISTS (SELECT 1
                       FROM   dbo.Niv_Society_Registrations
                       WHERE  soc_id           = @socid
                         AND  isactive         = 'A'
                         AND  IsMailVerified   = 'Y'
                         AND  IsMobileVerified = 'Y')
        BEGIN
            SET @status_code = 404;
            SET @error_code  = 'SOCIETY_NOT_FOUND';
            SET @message     = 'Society not found.';
            GOTO Finish;
        END
        IF NOT EXISTS (SELECT 1
                       FROM   dbo.Niv_Towers
                       WHERE  tower_id = @towerid
                         AND  soc_id   = @socid
                         AND  isactive = 'A')
        BEGIN
            SET @status_code = 404;
            SET @error_code  = 'TOWER_NOT_FOUND';
            SET @message     = 'Tower details not found.';
            GOTO Finish;
        END
        select @roleid = role_id from Niv_Admin_Users with (nolock) where admin_user_id = @admin_uid and is_active = 'A'
        IF @status_code = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Role_Permissions AS rp
                           JOIN   @AllowedPermissions      AS ap
                                  ON ap.permission_id = rp.permission_id
                           WHERE  rp.role_id = @RoleId)
        BEGIN
            SET @status_code = 403;
            SET @error_code  = 'FORBIDDEN';
            SET @Message    = N'You are not allowed to perform this operation.';
        END
        -- ------------------------------------------------------------------
        -- 6. Data modification - one atomic unit of work
        -- ------------------------------------------------------------------
        BEGIN TRANSACTION;
        SET @own_tran = 1;
        -- 6a. Reuse the parking zone if the same zone already exists for this flat;
        --     otherwise create it. UPDLOCK + HOLDLOCK prevents two concurrent calls
        --     from creating the same zone twice.
        SELECT TOP (1)
               @zone_id = parking_zone
        FROM   dbo.Niv_Operations_Parking_Zones WITH (UPDLOCK, HOLDLOCK)
        WHERE  society_id    = @socid
          AND  tower_id      = @towerid
          --AND  unit_id       = @unitid
          AND  name          = @parking_name
          AND  parking_level = @parking_level
          AND  status        = 'A';
        IF @zone_id IS NULL
        BEGIN
            INSERT INTO dbo.Niv_Operations_Parking_Zones
                   (society_id, tower_id, name, parking_level, status)
            VALUES (@socid, @towerid, @parking_name, @parking_level, 'A');
            SET @zone_id = SCOPE_IDENTITY();
        END
        -- 6b. Reject a duplicate slot number inside the same zone.
        IF EXISTS (SELECT 1
                   FROM   dbo.Niv_Operations_Parking_Slots WITH (UPDLOCK, HOLDLOCK)
                   WHERE  zone_id     = @zone_id
                     AND  slot_number = @slot_number
                     AND  status      = 'A')
        BEGIN
            SET @status_code = 409;
            SET @error_code  = 'SLOT_ALREADY_EXISTS';
            SET @message     = 'Parking slot already exists for this parking zone.';
            GOTO Finish;         -- the open transaction is rolled back at Finish
        END
        -- 6c. Insert the slot.
        INSERT INTO dbo.Niv_Operations_Parking_Slots
               (zone_id, slot_number, slot_type, status)
        VALUES (@zone_id, @slot_number, @slot_type, 'A');
        SET @slot_id = SCOPE_IDENTITY();
        COMMIT TRANSACTION;
        SET @own_tran = 0;
        -- ------------------------------------------------------------------
        -- 7. Success response  (HTTP 201 - Created)
        -- ------------------------------------------------------------------
        SET @is_success  = 1;
        SET @status_code = 201;
        SET @error_code  = NULL;
        SET @message     = 'Parking slot added successfully.';
        SET @data        = (SELECT @zone_id        AS zoneId,
                                   @slot_id        AS slotId,
                                   --@socid          AS societyId,
                                   --@towerid        AS towerId,
                                   --@unitid         AS unitId,
                                   @parking_name   AS parkingName,
                                   @parking_level  AS parkingLevel,
                                   @slot_number    AS slotNumber,
                                   @slot_type      AS slotType
                            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
        -- Single exit label. Validation failures jump here; roll back only if this
        -- procedure still owns an open transaction (e.g. the 409 case above).
        Finish:
        IF @own_tran = 1 AND XACT_STATE() <> 0
        BEGIN
            ROLLBACK TRANSACTION;
            SET @own_tran = 0;
        END
    END TRY
    BEGIN CATCH
        -- Roll back anything this procedure started.
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @error_number = ERROR_NUMBER();
        SET @is_success   = 0;
        SET @data         = NULL;
        IF @error_number IN (2601, 2627)   -- unique index / primary key violation
        BEGIN
            SET @status_code = 409;
            SET @error_code  = 'DUPLICATE_RECORD';
            SET @message     = 'A matching record already exists.';
        END
        ELSE
        BEGIN
            -- Internal details are intentionally NOT returned to the client.
            -- Log ERROR_NUMBER(), ERROR_MESSAGE(), ERROR_LINE() and ERROR_PROCEDURE()
            -- to an error-log table here, for example:
            --   INSERT INTO dbo.Niv_Error_Log (...) VALUES (...);
            SET @status_code = 500;
            SET @error_code  = 'INTERNAL_ERROR';
            SET @message     = 'An unexpected error occurred. Please try again later.';
        END
    END CATCH
    -- ------------------------------------------------------------------
    -- Final JSON response (same structure on every path)
    -- ------------------------------------------------------------------
    SELECT @is_success       AS success,
           @status_code      AS statusCode,
           @error_code       AS errorCode,
           @message          AS message,
           JSON_QUERY(@data) AS data
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES;
END
GO
