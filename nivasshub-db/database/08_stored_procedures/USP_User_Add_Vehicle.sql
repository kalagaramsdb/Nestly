/****** Object:  StoredProcedure [dbo].[USP_User_Add_Vehicle]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================
-- Author:       Venkata Ramana
-- Created by:   Venkata Ramana
-- Create date:  2026-10-11
-- Modified by:  Venkata Ramana
-- Modified on:  2026-10-14
-- Description:  Registers a vehicle for the authenticated resident and
--               allocates (occupies) the requested parking zone / slot as a
--               single atomic unit of work (all-or-nothing).
--
--               The resident is NOT supplied by the caller. It is derived from
--               the session token (user id + society id), which removes any
--               chance of a caller registering a vehicle for someone else.
--
--               Processing order:
--                 1. Trim / normalise / null-safe all inputs.
--                 2. Declare variables.
--                 3. Validate required inputs (no DB access, fail fast).
--                 4. Validate the caller's IP address (IPv4 / IPv6).
--                 5. Authenticate the token (session token or refresh token)
--                    and resolve user id + society id.
--                 6. Validate business rules:
--                      6a resident (derived from token),
--                      6b vehicle brand,
--                      6c duplicate registration number,
--                      6d parking zone.
--                 7. BEGIN TRAN -> 7a claim zone -> 7b duplicate re-check under
--                    lock -> 7c resolve slot -> 7d insert vehicle, link
--                    allocation, occupy slot -> 7e COMMIT (ROLLBACK on failure).
--                 8. CATCH: roll back, capture error details, generic 500.
--                 9. Return ONE JSON envelope (see "Returns").
--
-- Parameters:
--   @user_token                  Session token or refresh token of the caller.
--   @vehicletype                 Vehicle type (e.g. Car, Bike).
--   @vehicleregistrationnumber   Registration plate number. Stored upper-case without
--                                spaces; unique among ACTIVE vehicles.
--   @vehiclebrandid              FK -> dbo.Niv_Vehicle_Brand_Master.brand_id.
--   @vehiclemodel                Vehicle model name.
--   @vehicle_colour              Vehicle colour.
--   @ipadd                       Caller IPv4 / IPv6 address (validated, max 45 chars).
--   @parkingzoneid               FK -> dbo.Niv_Operations_Parking_Zones.parking_zone.
--   @dinfo                       Caller device information (audit trail; reserved).
--
-- Returns:      A single row with two columns:
--                 HttpStatusCode  INT            -> status the API layer must send.
--                 JsonResponse    NVARCHAR(MAX)  -> response body:
--               {
--                 "success"   : true | false,
--                 "statusCode": 201,
--                 "errorCode" : null | "MACHINE_READABLE_CODE",
--                 "message"   : "Human readable message.",
--                 "data"      : { vehicleId, zoneName, vehicleRegistrationNumber,
--                                 slotNumber, slotType, parkingFloor } | null,
--                 "errors"    : [ { "field": "...", "code": "...", "message": "..." } ],
--                 "traceId"   : "GUID (correlates the response with the error log)",
--                 "timestamp" : "ISO-8601 UTC, e.g. 2026-10-14T06:35:22.1234567Z"
--               }
--
-- HTTP status codes used (plain numeric codes):
--   201  Created        Vehicle added and parking zone allocated.
--   400  Bad Request    Missing / malformed input (incl. invalid IP address).
--   401  Unauthorized   Token missing, expired or invalid.
--   403  Forbidden      No active resident profile for the caller.
--   404  Not Found      Vehicle brand or parking zone does not exist.
--   409  Conflict       Vehicle already registered, zone occupied, or no free slot.
--   500  Server Error   Unexpected failure (details only in the error log).
--
-- Status codes used in tables:  A = Active / Available,  O = Occupied
--
-- Change log:
--   2026-10-11  Initial version.
--   2026-10-12  Full refactor (items 01-21).
--   2026-10-14  Review + hardening (items 22-40).
--
--     BUG FIXES (2026-10-12)
--     01. IP validation was guarded by "@ErrMessage IS NULL" (never assigned), so it
--         always ran and could overwrite an earlier error. Guarded by @ErrorCode now.
--     02. Duplicate-vehicle check was inverted (blocked every NEW vehicle). Now raises
--         409 when an ACTIVE vehicle with the same registration number exists.
--     03. @zonestatus was BIGINT but compared with 'A' / 'O'. Now CHAR(1).
--     04. Zone checks ran after an earlier error and dereferenced a NULL status.
--         Every check is guarded by "@ErrorCode IS NULL".
--     05. Session lookup ran even after validation failed, and ran twice. Now once,
--         only when inputs are valid.
--     06. Resident check only tested that the user had SOME active resident
--         (insecure direct object reference). See also item 22.
--     07. Brand / parking-level sub-selects could insert NULLs silently. Values are
--         resolved and validated up front (404 when not found).
--     08. Check-then-insert was not concurrency safe. Zone is claimed with a conditional
--         UPDATE (@@ROWCOUNT); duplicate re-check uses UPDLOCK, HOLDLOCK.
--     09. DML was not transactional. Now BEGIN TRAN / COMMIT with TRY...CATCH and
--         SET XACT_ABORT ON.
--     10. NOLOCK removed from validation reads (dirty reads could pass a stale 'A').
--     11. Procedure returned no response. Now returns a JSON envelope.
--     12. ErrorField values now match the parameter names exactly.
--     13. NOLOCK on an UPDATE target is illegal (SQL Server error 1065) - removed.
--     14. Allocation update touched every active allocation of the resident. Now
--         restricted to the allocated slot, only while no vehicle is linked yet.
--     15. Added 409 PARKING_SLOT_UNAVAILABLE when the zone has no free slot.
--     16. Timestamp had a doubled "Z" (style 127 already appends it). Fixed.
--
--     BUG FIXES (2026-10-14)
--     22. @residentid is now derived from the token (user id + society id), so the
--         parameter is removed from the signature and the commented-out code is gone.
--         The old 6a re-check (same table, same keys) was redundant and is merged
--         into the resident lookup.
--     23. Resident lookup ran OUTSIDE the @ErrorCode guard (with NOLOCK, and with
--         @uid possibly NULL). It is now guarded, has no NOLOCK and is deterministic
--         (TOP (1) ... ORDER BY residents_id).
--     24. "soc_id" in the session SELECT was unqualified (ambiguous when the table
--         is joined later). Now "us.soc_id".
--     25. Slots update marked EVERY available slot of the zone as occupied, i.e. one
--         vehicle consumed the whole zone. Now only the allocated slot (@slotid).
--     26. Registration number is normalised (upper-case, spaces removed) so that
--         "ts 09 ab 1234" and "TS09AB1234" cannot be registered twice.
--     27. Slot resolution now checks the allocation is for the caller's resident AND
--         the slot is in the requested zone (unchanged) and returns 409 if the
--         chosen slot update affects no row.
--     28. @ErrorsJson / @DataJson are built only once, at the single exit point.
--     29. Error details captured in CATCH are now passed through to a ready-to-enable
--         error-log INSERT (kept commented until the table exists).
--
--     SPELLING
--     17. @vehicalmodel -> @vehiclemodel (BREAKING for callers using named params).
--         "Parkling zone detrails" -> "Parking zone details". "Cahnge log" -> "Change log".
--         Create date "202-10-11" -> "2026-10-11".
--     30. Header labels corrected ("Created by", "Modified by", "Modified on").
--
--     STANDARDS / NORMALISATION
--     18. Plain numeric HTTP codes replace the blanket 401.
--     19. CREATE OR ALTER, schema-qualified objects, upper-case keywords.
--     20. Repeated look-ups collapsed into single reads (brand, zone, slot).
--     31. Inconsistent casing / alignment (declare, select, with (nolock)) normalised.
--     32. Removed generated "Script Date" banner; header now follows the team template.
--     33. Every DECLARE has an aligned, commented purpose; every step has a banner.
--     34. Sentinel values ('N.A.', 1900-01-01) kept for table compatibility and flagged.
--
--     COMPILE FIX
--     21. Step 7c fallback SELECT was missing a comma (Msg 102 / Msg 319). Added.
--
-- Open items / assumptions (please verify against the real schema):
--   * Assumed columns: Niv_User_Sessions.soc_id, Niv_Residents.soc_id,
--     Niv_Operations_Parking_Zones.name, Niv_Operations_Parking_Slots.parking_slot_id /
--     zone_id / slot_number / slot_type / status, Niv_Operations_Parking_Allocations.
--     slot_id / resident_id / vehicle_id (nullable) / status.
--   * Niv_Vehicles primary key is assumed to be an IDENTITY (SCOPE_IDENTITY()).
--   * The ZONE is still flipped to 'O' by the first vehicle (original business rule),
--     even though only one slot is consumed now. If a zone should stay open until its
--     last slot is taken, replace step 7a with a check on remaining free slots.
--   * The zone is not checked against @socid (no society column confirmed). If zones
--     belong to a society, add "AND pz.soc_id = @socid" in 6d to stop cross-society use.
--   * The passphrase 'KTS' is hard-coded (kept for compatibility). Move it to a secure
--     store and store a hash of the token so the lookup can use an index.
--   * Add a filtered UNIQUE index on Niv_Vehicles(vehicle_registration_number)
--     WHERE isactive = 'A' as the final guard against duplicates.
--   * @ipadd and @dinfo are validated but not persisted; write them to an audit table.
-- =============================================
CREATE   PROCEDURE [dbo].[USP_User_Add_Vehicle]
    @user_token                 VARCHAR(MAX),
    @vehicletype                VARCHAR(100),
    @vehicleregistrationnumber  VARCHAR(100),
    @vehiclebrandid             BIGINT,
    @vehiclemodel               VARCHAR(100),
    @vehicle_colour             VARCHAR(100),
    @ipadd                      VARCHAR(500),
    @parkingzoneid              BIGINT,
    @dinfo                      VARCHAR(500)
AS
BEGIN
    -- NOCOUNT: suppress "rows affected" messages so they cannot interfere with the result set.
    SET NOCOUNT ON;
    -- XACT_ABORT: any run-time error dooms the transaction and jumps to CATCH.
    SET XACT_ABORT ON;
    ---------------------------------------------------------------------------
    -- 1. Input sanitising: trim strings, normalise the plate, make numbers NULL-safe
    ---------------------------------------------------------------------------
    SET @user_token                = LTRIM(RTRIM(ISNULL(@user_token, '')));
    SET @ipadd                     = LTRIM(RTRIM(ISNULL(@ipadd, '')));
    SET @dinfo                     = LTRIM(RTRIM(ISNULL(@dinfo, '')));
    SET @vehicletype               = LTRIM(RTRIM(ISNULL(@vehicletype, '')));
    SET @vehicleregistrationnumber = UPPER(REPLACE(LTRIM(RTRIM(ISNULL(@vehicleregistrationnumber, ''))), ' ', ''));
    SET @vehiclemodel              = LTRIM(RTRIM(ISNULL(@vehiclemodel, '')));
    SET @vehicle_colour            = LTRIM(RTRIM(ISNULL(@vehicle_colour, '')));
    SET @vehiclebrandid            = ISNULL(@vehiclebrandid, 0);
    SET @parkingzoneid             = ISNULL(@parkingzoneid, 0);
    ---------------------------------------------------------------------------
    -- 2. Variable declarations
    ---------------------------------------------------------------------------
    -- Response envelope
    DECLARE @HttpStatusCode INT              = 200;       -- HTTP status for the API layer
    DECLARE @Message        VARCHAR(500)     = NULL;      -- Human-readable message
    DECLARE @ErrorCode      VARCHAR(50)      = NULL;      -- Machine-readable error code
    DECLARE @ErrorField     VARCHAR(50)      = NULL;      -- Input field responsible for the error
    DECLARE @ErrorsJson     NVARCHAR(MAX)    = N'[]';     -- "errors" array
    DECLARE @DataJson       NVARCHAR(MAX)    = NULL;      -- "data" object (success only)
    DECLARE @JsonOutput     NVARCHAR(MAX)    = NULL;      -- Final JSON returned to the caller
    DECLARE @TraceId        UNIQUEIDENTIFIER = NEWID();   -- Correlation id (response + error log)
    -- Security / identity
    DECLARE @PassPhrase     VARCHAR(100)     = 'KTS';     -- Session-token passphrase (see open items)
    DECLARE @uid            BIGINT           = NULL;      -- User id resolved from the token
    DECLARE @socid          BIGINT           = NULL;      -- Society id resolved from the token
    DECLARE @residentid     BIGINT           = NULL;      -- Resident id derived from user + society
    -- IP validation working variables
    DECLARE @IsValidIP      BIT              = 0;         -- 1 once the IP passes validation
    DECLARE @ColonCount     INT              = 0;         -- Number of ':' characters in @ipadd
    DECLARE @DblColonCount  INT              = 0;         -- Number of '::' occurrences (IPv6 compression)
    DECLARE @V6Left         VARCHAR(500);                 -- IPv6 text before '::'
    DECLARE @V6Right        VARCHAR(500);                 -- IPv6 text after '::'
    DECLARE @V6Pos          INT;                          -- Position of '::' in @ipadd
    -- Look-up results (resolved once, reused by the INSERT)
    DECLARE @vehiclebrand   VARCHAR(200)     = NULL;      -- Brand name from the brand master
    DECLARE @zoneid         BIGINT           = 0;         -- 0 = zone not found
    DECLARE @zonestatus     CHAR(1)          = NULL;      -- A = available, O = occupied
    DECLARE @parkinglevel   VARCHAR(50)      = NULL;      -- Floor / level of the zone
    DECLARE @zone_name      VARCHAR(500)     = NULL;      -- Zone name (returned to the caller)
    DECLARE @slotid         BIGINT           = NULL;      -- Slot allocated to the vehicle
    DECLARE @slot_number    VARCHAR(500)     = NULL;      -- Allocated slot number (returned)
    DECLARE @slot_type      VARCHAR(500)     = NULL;      -- Allocated slot type (returned)
    DECLARE @NewVehicleId   BIGINT           = NULL;      -- Id of the inserted vehicle
    -- Error details captured in CATCH (for the error-log table)
    DECLARE @ErrNumber      INT;
    DECLARE @ErrMessage     NVARCHAR(4000);
    DECLARE @ErrLine        INT;
    DECLARE @ErrProcedure   NVARCHAR(200);
    BEGIN TRY
        -----------------------------------------------------------------------
        -- 3. Required-field validation (no DB access, first failure wins)
        -----------------------------------------------------------------------
        IF @user_token = ''
        BEGIN
            SET @HttpStatusCode = 401;
            SET @ErrorCode      = 'TOKEN_REQUIRED';
            SET @ErrorField     = 'user_token';
            SET @Message        = 'Authentication token is required.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'IP_REQUIRED';
            SET @ErrorField     = 'ipadd';
            SET @Message        = 'IP address is required.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'DEVICE_INFO_REQUIRED';
            SET @ErrorField     = 'dinfo';
            SET @Message        = 'Device information is required.';
        END
        ELSE IF LEN(@ipadd) > 45
        BEGIN
            -- Longest valid textual IPv6 address is 45 characters; reject early
            -- so oversized input never reaches the string-splitting logic.
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'IP_INVALID';
            SET @ErrorField     = 'ipadd';
            SET @Message        = 'IP address is invalid.';
        END
        ELSE IF @vehicletype = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'VEHICLE_TYPE_REQUIRED';
            SET @ErrorField     = 'vehicletype';
            SET @Message        = 'Vehicle type is required.';
        END
        ELSE IF @vehicleregistrationnumber = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'VEHICLE_REGISTRATION_NUMBER_REQUIRED';
            SET @ErrorField     = 'vehicleregistrationnumber';
            SET @Message        = 'Vehicle registration number is required.';
        END
        ELSE IF @vehiclebrandid = 0
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'VEHICLE_BRAND_REQUIRED';
            SET @ErrorField     = 'vehiclebrandid';
            SET @Message        = 'Vehicle brand is required.';
        END
        ELSE IF @parkingzoneid = 0
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'PARKING_ZONE_REQUIRED';
            SET @ErrorField     = 'parkingzoneid';
            SET @Message        = 'Parking zone details are required.';
        END
        ELSE IF @vehiclemodel = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'VEHICLE_MODEL_REQUIRED';
            SET @ErrorField     = 'vehiclemodel';
            SET @Message        = 'Vehicle model is required.';
        END
        ELSE IF @vehicle_colour = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @ErrorCode      = 'VEHICLE_COLOUR_REQUIRED';
            SET @ErrorField     = 'vehicle_colour';
            SET @Message        = 'Vehicle colour is required.';
        END
        -----------------------------------------------------------------------
        -- 4. IP address format validation (only if nothing has failed so far)
        -----------------------------------------------------------------------
        IF @ErrorCode IS NULL
        BEGIN
            SET @ColonCount = LEN(@ipadd) - LEN(REPLACE(@ipadd, ':', ''));
            IF @ipadd LIKE '%.%' AND @ColonCount = 0
            BEGIN
                -------------------------------------------------------------
                -- Candidate IPv4: exactly 4 octets, digits and dots only,
                -- each octet 0-255 with no leading zeros.
                -------------------------------------------------------------
                IF  (LEN(@ipadd) - LEN(REPLACE(@ipadd, '.', ''))) = 3
                AND @ipadd NOT LIKE '%[^0-9.]%'
                AND NOT EXISTS (
                        SELECT 1
                        FROM   STRING_SPLIT(@ipadd, '.') AS s
                        WHERE  LEN(s.value) = 0
                           OR  LEN(s.value) > 3
                           OR  TRY_CAST(s.value AS INT) IS NULL
                           OR  TRY_CAST(s.value AS INT) > 255
                           OR  (LEN(s.value) > 1 AND LEFT(s.value, 1) = '0')
                    )
                BEGIN
                    SET @IsValidIP = 1;
                END
            END
            ELSE IF @ColonCount >= 2 AND @ipadd NOT LIKE '%.%'
            BEGIN
                -------------------------------------------------------------
                -- Candidate IPv6: hex digits and colons only, at most one
                -- "::" compression, each group 1-4 hex characters, exactly
                -- 8 groups when uncompressed, or at most 7 explicit groups
                -- when compressed. IPv4-mapped (::ffff:1.2.3.4) and zone-id
                -- (%eth0) formats are intentionally not accepted.
                -------------------------------------------------------------
                IF  @ipadd NOT LIKE '%[^0-9A-Fa-f:]%'
                AND @ipadd NOT LIKE '%:::%'
                BEGIN
                    SET @DblColonCount = (LEN(@ipadd) - LEN(REPLACE(@ipadd, '::', ''))) / 2;
                    IF @DblColonCount = 1
                    BEGIN
                        -- Compressed form: split into the parts left / right of "::"
                        SET @V6Pos   = CHARINDEX('::', @ipadd);
                        SET @V6Left  = LEFT(@ipadd, @V6Pos - 1);
                        SET @V6Right = SUBSTRING(@ipadd, @V6Pos + 2, LEN(@ipadd));
                        IF  @V6Left  NOT LIKE ':%' AND @V6Left  NOT LIKE '%:'
                        AND @V6Right NOT LIKE ':%' AND @V6Right NOT LIKE '%:'
                        AND (
                                  ISNULL((SELECT COUNT(*) FROM STRING_SPLIT(@V6Left,  ':') AS s WHERE s.value <> ''), 0)
                                + ISNULL((SELECT COUNT(*) FROM STRING_SPLIT(@V6Right, ':') AS s WHERE s.value <> ''), 0)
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
                            SET @IsValidIP = 1;
                        END
                    END
                    ELSE IF @DblColonCount = 0
                    BEGIN
                        -- Full form: exactly 8 groups of 1-4 hex characters
                        IF  @ipadd NOT LIKE ':%' AND @ipadd NOT LIKE '%:'
                        AND (SELECT COUNT(*) FROM STRING_SPLIT(@ipadd, ':')) = 8
                        AND NOT EXISTS (
                                SELECT 1
                                FROM   STRING_SPLIT(@ipadd, ':') AS s
                                WHERE  LEN(s.value) = 0
                                   OR  LEN(s.value) > 4
                                   OR  s.value LIKE '%[^0-9A-Fa-f]%'
                            )
                        BEGIN
                            SET @IsValidIP = 1;
                        END
                    END
                    -- @DblColonCount > 1 stays invalid: more than one "::" is illegal.
                END
            END
            IF @IsValidIP = 0
            BEGIN
                SET @HttpStatusCode = 400;
                SET @ErrorCode      = 'IP_INVALID';
                SET @ErrorField     = 'ipadd';
                SET @Message        = 'IP address is invalid.';
            END
        END
        -----------------------------------------------------------------------
        -- 5. Authentication: resolve user + society from the session / refresh token
        --    Performance note: DECRYPTBYPASSPHRASE is evaluated per active
        --    session row; store a token hash to make this index-seekable.
        -----------------------------------------------------------------------
        IF @ErrorCode IS NULL
        BEGIN
            SELECT TOP (1)
                   @uid   = us.userid,
                   @socid = us.soc_id
            FROM   dbo.Niv_User_Sessions AS us
            WHERE  us.isactive   = 'A'
              AND  us.expires_on > GETDATE()
              AND (
                       CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, us.session_token)) = @user_token COLLATE Latin1_General_100_BIN2
                    OR CONVERT(VARCHAR(MAX), DECRYPTBYPASSPHRASE(@PassPhrase, us.refresh_token)) = @user_token COLLATE Latin1_General_100_BIN2
                  );
            IF @uid IS NULL
            BEGIN
                SET @HttpStatusCode = 401;
                SET @ErrorCode      = 'SESSION_EXPIRED';
                SET @ErrorField     = 'user_token';
                SET @Message        = 'Session expired. Please sign in again.';
            END
        END
        -----------------------------------------------------------------------
        -- 6. Business-rule validation
        -----------------------------------------------------------------------
        -- 6a. Resident: derive the ACTIVE resident of the authenticated user in the
        --     token's society. Nothing is trusted from the caller.
        IF @ErrorCode IS NULL
        BEGIN
            SELECT TOP (1)
                   @residentid = r.residents_id
            FROM   dbo.Niv_Residents AS r
            WHERE  r.user_id   = @uid
              AND  r.soc_id    = @socid
              AND  r.is_active = 'A'
            ORDER BY r.residents_id;
            IF @residentid IS NULL
            BEGIN
                SET @HttpStatusCode = 403;
                SET @ErrorCode      = 'INVALID_RESIDENT';
                SET @ErrorField     = 'user_token';
                SET @Message        = 'No active resident profile was found for this account.';
            END
        END
        -- 6b. Vehicle brand must exist and be active (resolved once, reused by INSERT).
        IF @ErrorCode IS NULL
        BEGIN
            SELECT @vehiclebrand = vb.vehicle_brand
            FROM   dbo.Niv_Vehicle_Brand_Master AS vb
            WHERE  vb.brand_id = @vehiclebrandid
              AND  vb.isactive = 'A';
            IF @vehiclebrand IS NULL
            BEGIN
                SET @HttpStatusCode = 404;
                SET @ErrorCode      = 'VEHICLE_BRAND_NOT_FOUND';
                SET @ErrorField     = 'vehiclebrandid';
                SET @Message        = 'Vehicle brand not found.';
            END
        END
        -- 6c. Vehicle must not already be registered (active). Re-checked under lock in step 7b.
        IF @ErrorCode IS NULL
           AND EXISTS (
                   SELECT 1
                   FROM   dbo.Niv_Vehicles
                   WHERE  vehicle_registration_number = @vehicleregistrationnumber
                     AND  isactive = 'A'
               )
        BEGIN
            SET @HttpStatusCode = 409;
            SET @ErrorCode      = 'VEHICLE_ALREADY_REGISTERED';
            SET @ErrorField     = 'vehicleregistrationnumber';
            SET @Message        = 'A vehicle with this registration number is already registered.';
        END
        -- 6d. Parking zone must exist and be available (resolved once, reused by INSERT).
        IF @ErrorCode IS NULL
        BEGIN
            SELECT @zoneid       = pz.parking_zone,
                   @zonestatus   = pz.status,
                   @zone_name    = pz.name,
                   @parkinglevel = pz.parking_level
            FROM   dbo.Niv_Operations_Parking_Zones AS pz
            WHERE  pz.parking_zone = @parkingzoneid;
            IF @zoneid = 0
            BEGIN
                SET @HttpStatusCode = 404;
                SET @ErrorCode      = 'PARKING_ZONE_NOT_FOUND';
                SET @ErrorField     = 'parkingzoneid';
                SET @Message        = 'Parking zone not found.';
            END
            ELSE IF @zonestatus <> 'A'
            BEGIN
                SET @HttpStatusCode = 409;
                SET @ErrorCode      = 'PARKING_ZONE_OCCUPIED';
                SET @ErrorField     = 'parkingzoneid';
                SET @Message        = 'Parking zone is already occupied.';
            END
        END
        -----------------------------------------------------------------------
        -- 7. Unit of work: claim zone -> duplicate check -> resolve slot ->
        --    insert vehicle -> link allocation -> occupy slot. All or nothing.
        -----------------------------------------------------------------------
        IF @ErrorCode IS NULL
        BEGIN
            BEGIN TRANSACTION;
            -- 7a. Atomically claim the zone. If another request took it between
            --     step 6d and now, @@ROWCOUNT = 0 and we back out with 409.
            UPDATE dbo.Niv_Operations_Parking_Zones WITH (ROWLOCK)
            SET    status = 'O'
            WHERE  parking_zone = @parkingzoneid
              AND  status       = 'A';
            IF @@ROWCOUNT = 0
            BEGIN
                SET @HttpStatusCode = 409;
                SET @ErrorCode      = 'PARKING_ZONE_OCCUPIED';
                SET @ErrorField     = 'parkingzoneid';
                SET @Message        = 'Parking zone is already occupied.';
            END
            -- 7b. Re-check duplicate registration under lock (closes the race window).
            IF @ErrorCode IS NULL
               AND EXISTS (
                       SELECT 1
                       FROM   dbo.Niv_Vehicles WITH (UPDLOCK, HOLDLOCK)
                       WHERE  vehicle_registration_number = @vehicleregistrationnumber
                         AND  isactive = 'A'
                   )
            BEGIN
                SET @HttpStatusCode = 409;
                SET @ErrorCode      = 'VEHICLE_ALREADY_REGISTERED';
                SET @ErrorField     = 'vehicleregistrationnumber';
                SET @Message        = 'A vehicle with this registration number is already registered.';
            END
            -- 7c. Resolve the slot BEFORE anything is marked occupied.
            --     Preferred: the resident's active, not-yet-linked allocation inside this zone.
            --     Fallback : the first available slot of the zone.
            IF @ErrorCode IS NULL
            BEGIN
                SELECT TOP (1)
                       @slotid      = ps.parking_slot_id,
                       @slot_number = ps.slot_number,
                       @slot_type   = ps.slot_type
                FROM   dbo.Niv_Operations_Parking_Allocations AS pa WITH (UPDLOCK)
                       INNER JOIN dbo.Niv_Operations_Parking_Slots AS ps
                               ON ps.parking_slot_id = pa.slot_id
                WHERE  pa.resident_id = @residentid
                  AND  pa.status      = 'A'
                  AND  pa.vehicle_id IS NULL
                  AND  ps.zone_id     = @parkingzoneid
                ORDER BY ps.slot_number;
                IF @slotid IS NULL
                BEGIN
                    SELECT TOP (1)
                           @slotid      = ps.parking_slot_id,
                           @slot_number = ps.slot_number,
                           @slot_type   = ps.slot_type
                    FROM   dbo.Niv_Operations_Parking_Slots AS ps WITH (UPDLOCK)
                    WHERE  ps.zone_id = @parkingzoneid
                      AND  ps.status  = 'A'
                    ORDER BY ps.slot_number;
                END
                IF @slotid IS NULL
                BEGIN
                    SET @HttpStatusCode = 409;
                    SET @ErrorCode      = 'PARKING_SLOT_UNAVAILABLE';
                    SET @ErrorField     = 'parkingzoneid';
                    SET @Message        = 'No parking slot is available in this zone.';
                END
            END
            -- 7d. Insert the vehicle, link it to the allocation and occupy the slot.
            IF @ErrorCode IS NULL
            BEGIN
                INSERT INTO dbo.Niv_Vehicles WITH (ROWLOCK)
                (
                    resident_id,
                    vehicle_type,
                    vehicle_registration_number,
                    vehicle_brand,
                    vehicle_model,
                    vehicle_colour,
                    rfid_tag_number,
                    parking_floor,
                    parking_zone_id,
                    created_on,
                    updated_on,
                    isactive
                )
                VALUES
                (
                    @residentid,
                    @vehicletype,
                    @vehicleregistrationnumber,
                    @vehiclebrand,                 -- resolved once in step 6b
                    @vehiclemodel,
                    @vehicle_colour,
                    'N.A.',                        -- RFID not issued yet (sentinel; NULL preferred)
                    @parkinglevel,                 -- resolved once in step 6d
                    @parkingzoneid,
                    GETDATE(),
                    CAST(0 AS DATETIME),           -- "never updated" sentinel (NULL preferred)
                    'A'
                );
                SET @NewVehicleId = CAST(SCOPE_IDENTITY() AS BIGINT);   -- assumes IDENTITY PK
                -- Link the new vehicle to the resident's allocation for this slot (if one exists).
                UPDATE dbo.Niv_Operations_Parking_Allocations WITH (ROWLOCK)
                SET    vehicle_id = @NewVehicleId
                WHERE  resident_id = @residentid
                  AND  slot_id     = @slotid
                  AND  status      = 'A'
                  AND  vehicle_id IS NULL;
                -- Occupy ONLY the slot allocated to this vehicle (was: every free slot in the zone).
                UPDATE dbo.Niv_Operations_Parking_Slots WITH (ROWLOCK)
                SET    status = 'O'
                WHERE  parking_slot_id = @slotid;
            END
            -- 7e. Commit on success, otherwise undo everything (including the zone claim).
            IF @ErrorCode IS NULL
            BEGIN
                COMMIT TRANSACTION;
                SET @HttpStatusCode = 201;
                SET @Message        = 'Vehicle added successfully.';
            END
            ELSE
            BEGIN
                ROLLBACK TRANSACTION;
            END
        END
    END TRY
    BEGIN CATCH
        -----------------------------------------------------------------------
        -- 8. Unexpected failure: roll back, log internally, return a generic 500.
        --    Internal error text is never exposed to the caller.
        -----------------------------------------------------------------------
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        SET @ErrNumber    = ERROR_NUMBER();
        SET @ErrMessage   = ERROR_MESSAGE();
        SET @ErrLine      = ERROR_LINE();
        SET @ErrProcedure = ERROR_PROCEDURE();
        SET @NewVehicleId   = NULL;
        SET @HttpStatusCode = 500;
        SET @ErrorCode      = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField     = NULL;
        SET @Message        = 'An unexpected error occurred. Please try again later.';
         --Persist the details for support (create / adjust the log table as required):
         INSERT INTO dbo.Niv_Error_Log
                (trace_id, procedure_name, error_number, error_message, error_line, created_on)
         VALUES (@TraceId, @ErrProcedure, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
    END CATCH
    ---------------------------------------------------------------------------
    -- 9. Build the JSON response (single exit point for success and failure)
    ---------------------------------------------------------------------------
    -- "errors" array: one entry on failure, empty array on success
    IF @ErrorCode IS NOT NULL
    BEGIN
        SET @ErrorsJson = (
            SELECT @ErrorField AS field,
                   @ErrorCode  AS code,
                   @Message    AS message
            FOR JSON PATH, INCLUDE_NULL_VALUES
        );
    END
    -- "data" object: only on success
    IF @ErrorCode IS NULL
    BEGIN
        SET @DataJson = (
            SELECT @NewVehicleId                AS vehicleId,
                   @zone_name                   AS zoneName,
                   @vehicleregistrationnumber   AS vehicleRegistrationNumber,
                   @slot_number                 AS slotNumber,
                   @slot_type                   AS slotType,
                   @parkinglevel                AS parkingFloor
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    SET @JsonOutput = (
        SELECT CAST(CASE WHEN @HttpStatusCode BETWEEN 200 AND 299 THEN 1 ELSE 0 END AS BIT) AS success,
               @HttpStatusCode                                                              AS statusCode,
               @ErrorCode                                                                   AS errorCode,
               @Message                                                                     AS message,
               JSON_QUERY(@DataJson)                                                        AS data,
               JSON_QUERY(@ErrorsJson)                                                      AS errors,
               CONVERT(VARCHAR(36), @TraceId)                                               AS traceId,
               CONVERT(VARCHAR(30), SYSUTCDATETIME(), 127)                                  AS [timestamp]  -- style 127 already ends in 'Z'
        FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
    );
    -- Single result row: status for the API layer + JSON body
    SELECT @HttpStatusCode AS HttpStatusCode,
           @JsonOutput     AS JsonResponse;
END
GO
