/****** Object:  StoredProcedure [dbo].[USP_Admin_Create_Shift]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
/* =============================================================================
   Author:        Venkata Ramana
   Description:   Creates, updates or soft-deletes a shift for a society.
                  - CREATE : inserts a new active shift. Rejected when the society
                             already has 24 hours of active shifts, or when the
                             new shift would push the total beyond 24 hours.
                  - UPDATE : changes name / start / end of an active shift that
                             belongs to the resolved society (24-hour limit is
                             re-checked, excluding the shift being edited).
                  - DELETE : soft delete (status 'A' -> 'N').
   Society resolution:
       IF @AdminId = @SuperAdminId (21)  -> society id comes from @socid (input)
       ELSE                              -> society id comes from
                                            Niv_Admin_Users.society_id of @AdminId
   Returns:       ONE row, ONE column [response] containing JSON envelope
                  (success, status, message, data, error, meta).
   Change log:
       2026-10-28  Revision 1 (see prior file for details).
       2026-10-29  Revision 2:
           - Society resolution now keyed on @AdminId = @SuperAdminId (was
             @RoleId = role 21). Named variable instead of a bare literal.
           - Society lookup (step 6) now accepts status 'A' or 'P', because
             USP_Admin_Society_Registration inserts isactive = 'P'.
             CONFIRM whether 'P' societies should really be allowed.
           - @@ROWCOUNT captured immediately after UPDATE (a SET in between
             was resetting it, so the "no rows" check never fired).
           - 24-hour capacity check now also runs on UPDATE (excluding the
             shift being edited).
           - Response data restored to include shiftId / societyId; status
             now maps 'A' -> ACTIVE and any other value -> DELETED.
   ============================================================================= */
CREATE   PROCEDURE [dbo].[USP_Admin_Create_Shift]
    @session_token  VARCHAR(MAX),
    @socid          BIGINT        = 0,
    @shiftname      VARCHAR(100)  = NULL,
    @shiftstarttime TIME          = NULL,
    @shiftendtime   TIME          = NULL,
    @ipadd          VARCHAR(100),
    @dinfo          VARCHAR(100),
    @action         VARCHAR(100),
    @shiftid        BIGINT        = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    /* ---------------- Constants / configuration ---------------- */
    DECLARE @PassPhrase       VARCHAR(20) = 'KTS';   -- NOTE: move to a secure store
    DECLARE @SuperAdminId     BIGINT      = 21;      -- admin_user_id allowed to choose any society
    DECLARE @MaxShiftMinutes  INT         = 540;     -- 9 hours
    DECLARE @MinutesInDay     INT         = 1440;    -- 24 hours
    /* ---------------- Response state ---------------- */
    DECLARE @StatusCode  INT              = 200;
    DECLARE @ErrorCode   VARCHAR(50)      = NULL;
    DECLARE @ErrorField  VARCHAR(100)     = NULL;
    DECLARE @Message     NVARCHAR(2048)   = N'';
    DECLARE @ReferenceId UNIQUEIDENTIFIER = NEWID();
    DECLARE @Now         DATETIME         = GETDATE();
    DECLARE @Response    NVARCHAR(MAX)    = NULL;
    DECLARE @DataJson    NVARCHAR(MAX)    = NULL;
    /* ---------------- Working variables ---------------- */
    DECLARE @RoleId           BIGINT        = NULL;
    DECLARE @AdminId          BIGINT        = NULL;
    DECLARE @FnErrorCode      INT           = NULL;
    DECLARE @FnErrorMsg       VARCHAR(500)  = NULL;
    DECLARE @RetrievedSocId   BIGINT        = 0;
    DECLARE @ResolvedSocId    BIGINT        = 0;
    DECLARE @SocietyName      VARCHAR(200)  = NULL;
    DECLARE @TargetShiftId    BIGINT        = 0;
    DECLARE @OldValueJson     NVARCHAR(MAX) = NULL;
    DECLARE @NewValueJson     NVARCHAR(MAX) = NULL;
    DECLARE @NewShiftMinutes  INT           = 0;
    DECLARE @ExistingMinutes  INT           = 0;
    DECLARE @RemainingMinutes INT           = 0;
    DECLARE @AuditAction      VARCHAR(50)   = NULL;
    DECLARE @RowsAffected     INT           = 0;
    -- Permissions that allow shift management
    DECLARE @AllowedPermissions TABLE (permission_id INT PRIMARY KEY);
    INSERT INTO @AllowedPermissions (permission_id)
    VALUES (1), (21), (41), (61);
    BEGIN TRY
        /* =====================================================================
           1. Sanitise input
           ===================================================================== */
        SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
        SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd, '')));
        SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo, '')));
        SET @shiftname     = LTRIM(RTRIM(ISNULL(@shiftname, '')));
        SET @action        = UPPER(LTRIM(RTRIM(ISNULL(@action, ''))));
        SET @socid         = ISNULL(@socid, 0);
        SET @shiftid       = ISNULL(@shiftid, 0);
        /* =====================================================================
           2. Validate input (400 Bad Request)
           ===================================================================== */
        IF @session_token = ''
        BEGIN
            SET @StatusCode = 400; SET @ErrorCode = 'VALIDATION_ERROR';
            SET @ErrorField = 'session_token'; SET @Message = N'Session token is required.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @StatusCode = 400; SET @ErrorCode = 'VALIDATION_ERROR';
            SET @ErrorField = 'ip_address'; SET @Message = N'IP address is required.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @StatusCode = 400; SET @ErrorCode = 'VALIDATION_ERROR';
            SET @ErrorField = 'device_info'; SET @Message = N'Device information is required.';
        END
        ELSE IF @action = ''
        BEGIN
            SET @StatusCode = 400; SET @ErrorCode = 'VALIDATION_ERROR';
            SET @ErrorField = 'action'; SET @Message = N'Action is required.';
        END
        ELSE IF @action NOT IN ('CREATE', 'UPDATE', 'DELETE')
        BEGIN
            SET @StatusCode = 400; SET @ErrorCode = 'VALIDATION_ERROR';
            SET @ErrorField = 'action'; SET @Message = N'Invalid action. Allowed values are CREATE, UPDATE and DELETE.';
        END
        ELSE IF @action IN ('UPDATE', 'DELETE') AND @shiftid <= 0
        BEGIN
            SET @StatusCode = 400; SET @ErrorCode = 'VALIDATION_ERROR';
            SET @ErrorField = 'shift_id'; SET @Message = N'Select a shift to perform this action.';
        END
        ELSE IF @action IN ('CREATE', 'UPDATE') AND @shiftname = ''
        BEGIN
            SET @StatusCode = 400; SET @ErrorCode = 'VALIDATION_ERROR';
            SET @ErrorField = 'shift_name'; SET @Message = N'Enter the shift name.';
        END
        ELSE IF @action IN ('CREATE', 'UPDATE') AND @shiftstarttime IS NULL
        BEGIN
            SET @StatusCode = 400; SET @ErrorCode = 'VALIDATION_ERROR';
            SET @ErrorField = 'shiftstarttime'; SET @Message = N'Enter the shift start time.';
        END
        ELSE IF @action IN ('CREATE', 'UPDATE') AND @shiftendtime IS NULL
        BEGIN
            SET @StatusCode = 400; SET @ErrorCode = 'VALIDATION_ERROR';
            SET @ErrorField = 'shiftendtime'; SET @Message = N'Enter the shift end time.';
        END
        ELSE IF @action IN ('CREATE', 'UPDATE') AND @shiftstarttime = @shiftendtime
        BEGIN
            SET @StatusCode = 400; SET @ErrorCode = 'VALIDATION_ERROR';
            SET @ErrorField = 'shiftendtime'; SET @Message = N'Shift start time and end time cannot be the same.';
        END
        -- Shift duration in minutes (end <= start means the shift runs past midnight)
        IF @StatusCode = 200 AND @action IN ('CREATE', 'UPDATE')
        BEGIN
            SET @NewShiftMinutes = DATEDIFF(MINUTE, @shiftstarttime, @shiftendtime);
            IF @NewShiftMinutes <= 0
                SET @NewShiftMinutes = @NewShiftMinutes + @MinutesInDay;
            IF @NewShiftMinutes > @MaxShiftMinutes
            BEGIN
                SET @StatusCode = 400; SET @ErrorCode = 'VALIDATION_ERROR';
                SET @ErrorField = 'shiftendtime'; SET @Message = N'Shift duration cannot exceed 9 hours.';
            END
        END
        /* =====================================================================
           3. Validate admin session (401 Unauthorized)
           ===================================================================== */
        IF @StatusCode = 200
        BEGIN
            SELECT TOP (1)
                   @RoleId      = v.RoleId,
                   @AdminId     = v.AdminUserId,
                   @FnErrorCode = v.ErrorCode,
                   @FnErrorMsg  = v.ErrorMsg
            FROM   dbo.fn_ValidateAdminSession(@session_token, @PassPhrase, @Now) AS v;
            IF @FnErrorCode IS NULL
            BEGIN
                SET @StatusCode = 401; SET @ErrorCode = 'UNAUTHORIZED';
                SET @ErrorField = 'session_token'; SET @Message = N'Invalid or expired session.';
            END
            ELSE IF @FnErrorCode <> 200
            BEGIN
                SET @StatusCode = CASE WHEN @FnErrorCode BETWEEN 400 AND 499
                                       THEN @FnErrorCode ELSE 401 END;
                SET @ErrorCode  = CASE WHEN @StatusCode = 403 THEN 'FORBIDDEN' ELSE 'UNAUTHORIZED' END;
                SET @ErrorField = 'session_token';
                SET @Message    = ISNULL(@FnErrorMsg, N'Session validation failed.');
            END
        END
        /* =====================================================================
           4. Authorisation: role must hold at least one allowed permission (403)
           ===================================================================== */
        IF @StatusCode = 200
           AND NOT EXISTS (SELECT 1
                           FROM   dbo.Niv_Role_Permissions AS rp
                           JOIN   @AllowedPermissions      AS ap
                                  ON ap.permission_id = rp.permission_id
                           WHERE  rp.role_id = @RoleId)
        BEGIN
            SET @StatusCode = 403; SET @ErrorCode = 'FORBIDDEN';
            SET @Message = N'You are not allowed to perform this operation.';
        END
        /* =====================================================================
           5. Resolve the society
              - @AdminId = @SuperAdminId : society comes from @socid (input)
              - everyone else            : society comes from Niv_Admin_Users
           ===================================================================== */
        IF @StatusCode = 200 AND @AdminId = @SuperAdminId
        BEGIN
            IF @socid <= 0
            BEGIN
                SET @StatusCode = 400; SET @ErrorCode = 'VALIDATION_ERROR';
                SET @ErrorField = 'socid'; SET @Message = N'Select a society.';
            END
            ELSE
                SET @ResolvedSocId = @socid;
        END
        ELSE IF @StatusCode = 200
        BEGIN
            SELECT @RetrievedSocId = society_id
            FROM   dbo.Niv_Admin_Users
            WHERE  admin_user_id = @AdminId
              AND  is_active     = 'A';
            IF ISNULL(@RetrievedSocId, 0) = 0
            BEGIN
                SET @StatusCode = 403; SET @ErrorCode = 'FORBIDDEN';
                SET @Message = N'Your account is not mapped to an active society.';
            END
            ELSE
                SET @ResolvedSocId = @RetrievedSocId;
        END
        /* =====================================================================
           6. Society must exist and be active/pending (404)
              'P' is allowed because the registration procedure creates
              societies as 'P'. CONFIRM this is intended.
           ===================================================================== */
        IF @StatusCode = 200
        BEGIN
            SELECT @SocietyName = CONVERT(VARCHAR(200), DECRYPTBYPASSPHRASE(@PassPhrase, society_name))
            FROM   dbo.Niv_Society_Registrations
            WHERE  soc_id   = @ResolvedSocId
              AND  isactive IN ('A', 'P');
            IF @SocietyName IS NULL OR LTRIM(RTRIM(@SocietyName)) = ''
            BEGIN
                SET @StatusCode = 404; SET @ErrorCode = 'NOT_FOUND';
                SET @ErrorField = 'socid'; SET @Message = N'Society not found or inactive.';
            END
        END
        /* =====================================================================
           7. Business rules + data change, inside ONE transaction.
           ===================================================================== */
        IF @StatusCode = 200
        BEGIN
            BEGIN TRANSACTION;
            SET @TargetShiftId = CASE WHEN @action = 'CREATE' THEN 0 ELSE @shiftid END;
            -- 7a. UPDATE / DELETE: the shift must be active AND belong to this society
            IF @action IN ('UPDATE', 'DELETE')
            BEGIN
                SET @OldValueJson =
                (
                    SELECT sm.shift_id, sm.society_id, sm.shift_name,
                           sm.start_time, sm.end_time, sm.status
                    FROM   dbo.Niv_Shift_Master AS sm WITH (UPDLOCK, ROWLOCK)
                    WHERE  sm.shift_id   = @shiftid
                      AND  sm.society_id = @ResolvedSocId
                      AND  sm.status     = 'A'
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                );
                IF @OldValueJson IS NULL
                BEGIN
                    SET @StatusCode = 404; SET @ErrorCode = 'NOT_FOUND';
                    SET @ErrorField = 'shift_id'; SET @Message = N'Active shift not found.';
                END
            END
            -- 7b. CREATE / UPDATE: shift name must be unique among the society's active shifts
            IF @StatusCode = 200 AND @action IN ('CREATE', 'UPDATE')
               AND EXISTS (SELECT 1
                           FROM   dbo.Niv_Shift_Master WITH (UPDLOCK, HOLDLOCK)
                           WHERE  society_id = @ResolvedSocId
                             AND  status     = 'A'
                             AND  shift_name = @shiftname
                             AND  shift_id  <> @TargetShiftId)
            BEGIN
                SET @StatusCode = 409; SET @ErrorCode = 'DUPLICATE_SHIFT';
                SET @ErrorField = 'shift_name';
                SET @Message = N'A shift with this name already exists for the society.';
            END
            -- 7c. CREATE / UPDATE: total active shift time must not exceed 24 hours.
            --     For UPDATE the shift being edited is excluded (@TargetShiftId <> own id).
            IF @StatusCode = 200 AND @action IN ('CREATE', 'UPDATE')
            BEGIN
                SELECT @ExistingMinutes = ISNULL(SUM(CASE WHEN sm.end_time > sm.start_time
                                                          THEN DATEDIFF(MINUTE, sm.start_time, sm.end_time)
                                                          ELSE DATEDIFF(MINUTE, sm.start_time, sm.end_time) + @MinutesInDay
                                                     END), 0)
                FROM   dbo.Niv_Shift_Master AS sm WITH (UPDLOCK, HOLDLOCK)
                WHERE  sm.society_id = @ResolvedSocId
                  AND  sm.status     = 'A'
                  AND  sm.shift_id  <> @TargetShiftId;
                IF @action = 'CREATE' AND @ExistingMinutes >= @MinutesInDay
                BEGIN
                    SET @StatusCode = 409; SET @ErrorCode = 'SHIFT_HOURS_FULL';
                    SET @ErrorField = 'shiftstarttime';
                    SET @Message = N'All 24 hours are already filled for this society. No more shifts can be created.';
                END
                ELSE IF @ExistingMinutes + @NewShiftMinutes > @MinutesInDay
                BEGIN
                    SET @RemainingMinutes = CASE WHEN @MinutesInDay - @ExistingMinutes < 0
                                                 THEN 0 ELSE @MinutesInDay - @ExistingMinutes END;
                    SET @StatusCode = 409; SET @ErrorCode = 'SHIFT_HOURS_EXCEEDED';
                    SET @ErrorField = 'shiftendtime';
                    SET @Message    = CONCAT(N'This shift exceeds the 24-hour limit. Only ',
                                             @RemainingMinutes / 60, N' hour(s) ',
                                             @RemainingMinutes % 60, N' minute(s) are still available.');
                END
            END
            -- 7d. Perform the change
            IF @StatusCode = 200
            BEGIN
                IF @action = 'CREATE'
                BEGIN
                    INSERT INTO dbo.Niv_Shift_Master
                           (society_id, shift_name, start_time, end_time, created_on, updated_on, status)
                    VALUES (@ResolvedSocId, @shiftname, @shiftstarttime, @shiftendtime,
                            @Now, CAST(0 AS DATETIME), 'A');
                    SET @TargetShiftId = CAST(SCOPE_IDENTITY() AS BIGINT);
                    SET @AuditAction   = 'CREATE_SHIFT';
                END
                ELSE IF @action = 'UPDATE'
                BEGIN
                    UPDATE dbo.Niv_Shift_Master
                    SET    shift_name = @shiftname,
                           start_time = @shiftstarttime,
                           end_time   = @shiftendtime,
                           updated_on = @Now
                    WHERE  shift_id   = @shiftid
                      AND  society_id = @ResolvedSocId
                      AND  status     = 'A';
                    SET @RowsAffected = @@ROWCOUNT;   -- captured immediately
                    SET @AuditAction  = 'UPDATE_SHIFT';
                END
                ELSE    -- DELETE (soft delete)
                BEGIN
                    UPDATE dbo.Niv_Shift_Master
                    SET    status     = 'N',
                           updated_on = @Now
                    WHERE  shift_id   = @shiftid
                      AND  society_id = @ResolvedSocId
                      AND  status     = 'A';
                    SET @RowsAffected = @@ROWCOUNT;   -- captured immediately
                    SET @AuditAction  = 'DELETE_SHIFT';
                END
                IF @action IN ('UPDATE', 'DELETE') AND @RowsAffected = 0
                BEGIN
                    SET @StatusCode = 404; SET @ErrorCode = 'NOT_FOUND';
                    SET @ErrorField = 'shift_id'; SET @Message = N'Active shift not found.';
                END
            END
            -- 7e. Snapshot of the row after the change (audit + response data)
            IF @StatusCode = 200
            BEGIN
                SET @NewValueJson =
                (
                    SELECT sm.shift_id, sm.society_id, sm.shift_name,
                           sm.start_time, sm.end_time, sm.status
                    FROM   dbo.Niv_Shift_Master AS sm
                    WHERE  sm.shift_id = @TargetShiftId
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                );
                SET @DataJson =
                (
                    SELECT --sm.shift_id   AS shiftId,
                           --sm.society_id AS societyId,
                           sm.shift_name AS shiftName,
                           CONVERT(VARCHAR(8), sm.start_time, 108) AS startTime,
                           CONVERT(VARCHAR(8), sm.end_time,   108) AS endTime,
                           CASE WHEN sm.status = 'A' THEN 'ACTIVE' ELSE 'DELETED' END AS [status]
                    FROM   dbo.Niv_Shift_Master AS sm
                    WHERE  sm.shift_id = @TargetShiftId
                    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
                );
                -- 7f. Audit log (same transaction)
                INSERT INTO dbo.Niv_Admin_Audit_Logs
                       (admin_user_id, society_id, action, module_name, entity_type,
                        entity_id, old_value_json, new_value_json, ip_address, user_agent, created_at)
                VALUES (@AdminId, @ResolvedSocId, @AuditAction, 'SHIFT_MANAGEMENT', 'SHIFT',
                        @TargetShiftId, @OldValueJson, @NewValueJson,
                        LEFT(@ipadd, 45), @dinfo, @Now);
            END
            IF @StatusCode = 200
            BEGIN
                COMMIT TRANSACTION;
                SET @StatusCode = CASE WHEN @action = 'CREATE' THEN 201 ELSE 200 END;
                SET @Message    = CASE @action
                                      WHEN 'CREATE' THEN N'Shift created successfully.'
                                      WHEN 'UPDATE' THEN N'Shift updated successfully.'
                                      ELSE               N'Shift deleted successfully.'
                                  END;
            END
            ELSE
                ROLLBACK TRANSACTION;   -- business-rule failure: nothing was written
        END
    END TRY
    BEGIN CATCH
        DECLARE @ErrNumber  INT            = ERROR_NUMBER();
        DECLARE @ErrMessage NVARCHAR(4000) = LEFT(ERROR_MESSAGE(), 4000);
        DECLARE @ErrLine    INT            = ERROR_LINE();
        DECLARE @ErrProc    NVARCHAR(200)  = ISNULL(ERROR_PROCEDURE(), OBJECT_NAME(@@PROCID));
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        BEGIN TRY
            INSERT INTO dbo.Niv_Error_Log
                   (trace_id, procedure_name, error_number, error_message, error_line, created_on)
            VALUES (@ReferenceId, @ErrProc, @ErrNumber, @ErrMessage, @ErrLine, GETDATE());
        END TRY
        BEGIN CATCH
            -- swallow: logging must never hide the original error
        END CATCH
        SET @StatusCode = 500;
        SET @ErrorCode  = 'INTERNAL_SERVER_ERROR';
        SET @ErrorField = NULL;
        SET @DataJson   = NULL;
        SET @Message    = N'An unexpected error occurred. Please contact support with the reference id.';
    END CATCH
    /* =========================================================================
       8. Build the JSON response (single envelope for every outcome)
       ========================================================================= */
    IF @StatusCode IN (200, 201)
    BEGIN
        SET @Response =
        (
            SELECT CAST(1 AS BIT)                                    AS [success],
                   @StatusCode                                       AS [status],
                   @Message                                          AS [message],
                   JSON_QUERY(@DataJson)                             AS [data],
                   CAST(NULL AS NVARCHAR(10))                        AS [error],
                   CONVERT(VARCHAR(36), @ReferenceId)                AS [meta.referenceId],
                   CONVERT(VARCHAR(33), SYSUTCDATETIME(), 127) + 'Z' AS [meta.timestamp]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    ELSE
    BEGIN
        SET @Response =
        (
            SELECT CAST(0 AS BIT)                                    AS [success],
                   @StatusCode                                       AS [status],
                   @Message                                          AS [message],
                   CAST(NULL AS NVARCHAR(10))                        AS [data],
                   @ErrorCode                                        AS [error.code],
                   @ErrorField                                       AS [error.field],
                   @Message                                          AS [error.message],
                   CONVERT(VARCHAR(36), @ReferenceId)                AS [meta.referenceId],
                   CONVERT(VARCHAR(33), SYSUTCDATETIME(), 127) + 'Z' AS [meta.timestamp]
            FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
        );
    END
    SELECT @Response AS [response];
END
GO
