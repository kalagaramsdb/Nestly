/****** Object:  StoredProcedure [dbo].[USP_Get_Active_Vendor_Staff_Details]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE   PROCEDURE [dbo].[USP_Get_Active_Vendor_Staff_Details]
(
    @session_token VARCHAR(MAX),
    @ipadd         VARCHAR(500),
    @dinfo         VARCHAR(500)
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    ------------------------------------------------------------
    -- Step 1: Normalize input parameters
    ------------------------------------------------------------
    SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
    SET @ipadd         = LTRIM(RTRIM(ISNULL(@ipadd, '')));
    SET @dinfo         = LTRIM(RTRIM(ISNULL(@dinfo, '')));
    ------------------------------------------------------------
    -- Step 2: Declare variables
    ------------------------------------------------------------
    DECLARE @AdminId BIGINT = NULL;
    DECLARE @HttpStatusCode INT = 200;
    DECLARE @Message VARCHAR(500) =
        'Vendor and staff details retrieved successfully.';
    DECLARE @PassPhrase VARCHAR(100) = 'KTS';
    DECLARE @CurrentDateTime DATETIME = GETDATE();
    DECLARE @SessionErrorCode INT = NULL;
    DECLARE @SessionErrorMessage VARCHAR(200) = NULL;
    DECLARE @JsonOutput NVARCHAR(MAX) = NULL;
    DECLARE @ErrorCode VARCHAR(50) = NULL;
    BEGIN TRY
        ------------------------------------------------------------
        -- Step 3: Mandatory input validation
        ------------------------------------------------------------
        IF @session_token = ''
        BEGIN
            SET @HttpStatusCode = 401;
            SET @Message = 'Admin session token is required.';
        END
        ELSE IF @ipadd = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @Message = 'IP address is required.';
        END
        ELSE IF @dinfo = ''
        BEGIN
            SET @HttpStatusCode = 400;
            SET @Message = 'Device information is required.';
        END;
        ------------------------------------------------------------
        -- Step 4: Validate Admin Session
        ------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SELECT
                @AdminId = AdminUserId,
                @SessionErrorCode = ErrorCode,
                @SessionErrorMessage = ErrorMsg
            FROM dbo.fn_ValidateAdminSession
            (
                @session_token,
                @PassPhrase,
                @CurrentDateTime
            );
            IF ISNULL(@SessionErrorCode, 0) <> 200
            BEGIN
                SET @HttpStatusCode =
                    ISNULL(@SessionErrorCode, 401);
                SET @Message =
                    ISNULL(
                        @SessionErrorMessage,
                        'Admin session is invalid or expired.'
                    );
            END
        END;
        ------------------------------------------------------------
        -- Step 5: Validate Admin Society Assignment
        ------------------------------------------------------------
        IF @HttpStatusCode = 200
           AND @AdminId <> 21
        BEGIN
            IF NOT EXISTS
            (
                SELECT 1
                FROM dbo.Niv_Admin_Users
                WHERE admin_user_id = @AdminId
                  AND is_active = 'A'
                  AND society_id IS NOT NULL
            )
            BEGIN
                SET @HttpStatusCode = 404;
                SET @Message =
                    'No active society is assigned to this admin.';
            END
        END;
        ------------------------------------------------------------
        -- Step 6: Retrieve Active Vendor and Staff Details
        ------------------------------------------------------------
        IF @HttpStatusCode = 200
        BEGIN
            SET @JsonOutput =
            (
                SELECT
                    V.vendor_id AS vendorId,
                    LEFT(P.DecryptedPhone, 2)
                    + '6' +
                    RIGHT(P.DecryptedPhone, 2) AS phoneNumber,
                    S.staff_id AS staffId,
                    S.staff_type AS staffType
                FROM dbo.Niv_Vendor AS V
                INNER JOIN dbo.Niv_Staff_Details AS S
                    ON V.vendor_id = S.vendor_id
                CROSS APPLY
                (
                    SELECT
                        CONVERT
                        (
                            VARCHAR(30),
                            DECRYPTBYPASSPHRASE
                            (
                                @PassPhrase,
                                V.phone
                            )
                        ) AS DecryptedPhone
                ) AS P
                WHERE V.contract_status = 'A'
                  AND S.status = 'A'
                  AND P.DecryptedPhone IS NOT NULL
                  -- Admin Society Access Validation
                  AND dbo.UFN_Admin_Can_Access_Society
                      (
                          @AdminId,
                          V.society_id
                      ) = 1
                FOR JSON PATH
            );
            IF @JsonOutput IS NULL
            BEGIN
                SET @JsonOutput = '[]';
            END
        END;
    END TRY
    ------------------------------------------------------------
    -- Step 7: Error Handling
    ------------------------------------------------------------
    BEGIN CATCH
        SET @HttpStatusCode = 500;
        SET @Message =
            'An unexpected error occurred. Please try again later.';
        SET @JsonOutput = NULL;
    END CATCH;
    ------------------------------------------------------------
    -- Step 8: Build Standard JSON Response
    ------------------------------------------------------------
    IF @HttpStatusCode = 200
    BEGIN
        SET @JsonOutput =
        (
            SELECT
                CAST(1 AS BIT) AS success,
                @HttpStatusCode AS statusCode,
                @Message AS message,
                JSON_QUERY(@JsonOutput) AS data,
                CAST(NULL AS NVARCHAR(MAX)) AS errors,
                N'1.0' AS [meta.version],
                SYSUTCDATETIME() AS [meta.generatedAtUtc]
            FOR JSON PATH,
                WITHOUT_ARRAY_WRAPPER,
                INCLUDE_NULL_VALUES
        );
    END
    ELSE
    BEGIN
        SET @ErrorCode =
            CASE @HttpStatusCode
                WHEN 400 THEN 'BAD_REQUEST'
                WHEN 401 THEN 'UNAUTHORIZED'
                WHEN 403 THEN 'FORBIDDEN'
                WHEN 404 THEN 'NOT_FOUND'
                ELSE 'INTERNAL_SERVER_ERROR'
            END;
        SET @JsonOutput =
        (
            SELECT
                CAST(0 AS BIT) AS success,
                @HttpStatusCode AS statusCode,
                @Message AS message,
                CAST(NULL AS NVARCHAR(MAX)) AS data,
                JSON_QUERY
                (
                    (
                        SELECT
                            @ErrorCode AS code,
                            @Message AS message
                        FOR JSON PATH
                    )
                ) AS errors,
                N'1.0' AS [meta.version],
                SYSUTCDATETIME() AS [meta.generatedAtUtc]
            FOR JSON PATH,
                WITHOUT_ARRAY_WRAPPER,
                INCLUDE_NULL_VALUES
        );
    END;
    ------------------------------------------------------------
    -- Step 9: Return Response
    ------------------------------------------------------------
    SELECT @JsonOutput AS Result;
END;
GO
