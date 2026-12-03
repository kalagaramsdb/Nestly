/****** Object:  StoredProcedure [dbo].[USP_Admin_KYS_Details_Get]    Script Date: 12/3/2026 9:34:52 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE PROCEDURE [dbo].[USP_Admin_KYS_Details_Get]
	@session_token varchar(max)
AS
BEGIN
	-- SET NOCOUNT ON added to prevent extra result sets from
	-- interfering with SELECT statements.
	SET NOCOUNT ON;
	DECLARE @ErrorMsg          VARCHAR(500)   = NULL;   -- Response message
    DECLARE @ErrorCode         INT            = NULL;   -- HTTP-style response status
    DECLARE @PassPhrase        VARCHAR(100)   = 'KTS';
	DECLARE @soc_id    BIGINT         = 0;
	declare @currentdate as datetime
	declare @stat as varchar(10)
	DECLARE @ProfileJson NVARCHAR(MAX)  = NULL;
	SET @session_token = LTRIM(RTRIM(ISNULL(@session_token, '')));
	if @session_token = '' or @session_token is null
	begin
		SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Session token is required.';
	end
	select @soc_id = society_id, @currentdate = expires_at, @stat = status from Niv_Society_Tokens with (nolock) where CONVERT(VARCHAR(MAX), DecryptByPassPhrase('KTS', token)) = @session_token
	if @ErrorMsg is null and @stat <> 'P'
	begin
		SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Token is already used';
	end
	else if @currentdate >= GETDATE()
	begin
		SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Session Expired!';
	end
	else if not exists (select 1 from Niv_Society_Registrations with (nolock) where soc_id = @soc_id and isactive = 'P')
	begin
		SET @ErrorCode = 400;
        SET @ErrorMsg  = 'Society is already in active state!';
	end
	select @ProfileJson = dbo.fn_GetSocietyKYCStatus_JSON(@soc_id)
	 
    
END
GO
