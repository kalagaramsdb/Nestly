-- !! REVIEW BEFORE COMMITTING TO A SHARED REPO !!
-- Contains people's user names and role membership (many are db_owner).
-- Consider keeping the real file private and committing a trimmed version.
-- No passwords are present in this export.

/****** Object:  User [venkatesh]    Script Date: 12/3/2026 9:34:50 PM ******/
CREATE USER [venkatesh] WITHOUT LOGIN WITH DEFAULT_SCHEMA=[dbo]
GO

/****** Object:  User [nivass_hub_sreya]    Script Date: 12/3/2026 9:34:50 PM ******/
CREATE USER [nivass_hub_sreya] WITHOUT LOGIN WITH DEFAULT_SCHEMA=[dbo]
GO

/****** Object:  User [nivass_hub_nikitha]    Script Date: 12/3/2026 9:34:50 PM ******/
CREATE USER [nivass_hub_nikitha] WITHOUT LOGIN WITH DEFAULT_SCHEMA=[dbo]
GO

/****** Object:  User [nivass_hub_murali]    Script Date: 12/3/2026 9:34:50 PM ******/
CREATE USER [nivass_hub_murali] WITHOUT LOGIN WITH DEFAULT_SCHEMA=[dbo]
GO

/****** Object:  User [nivass_hub_backend_main_user]    Script Date: 12/3/2026 9:34:50 PM ******/
CREATE USER [nivass_hub_backend_main_user] FOR LOGIN [nivass_hub_backend_main_user] WITH DEFAULT_SCHEMA=[dbo]
GO

/****** Object:  User [nivass_hub_backend_main_admin]    Script Date: 12/3/2026 9:34:50 PM ******/
CREATE USER [nivass_hub_backend_main_admin] FOR LOGIN [nivass_hub_backend_main_admin] WITH DEFAULT_SCHEMA=[dbo]
GO

/****** Object:  User [manya_nivass_hub]    Script Date: 12/3/2026 9:34:50 PM ******/
CREATE USER [manya_nivass_hub] WITHOUT LOGIN WITH DEFAULT_SCHEMA=[dbo]
GO

/****** Object:  User [manya_nivass]    Script Date: 12/3/2026 9:34:50 PM ******/
CREATE USER [manya_nivass] WITHOUT LOGIN WITH DEFAULT_SCHEMA=[dbo]
GO

/****** Object:  User [manohar]    Script Date: 12/3/2026 9:34:50 PM ******/
CREATE USER [manohar] FOR LOGIN [manohar] WITH DEFAULT_SCHEMA=[dbo]
GO

/****** Object:  User [hst_tummala]    Script Date: 12/3/2026 9:34:50 PM ******/
CREATE USER [hst_tummala] FOR LOGIN [hst_tummala] WITH DEFAULT_SCHEMA=[dbo]
GO

/****** Object:  User [hmt]    Script Date: 12/3/2026 9:34:50 PM ******/
CREATE USER [hmt] WITHOUT LOGIN WITH DEFAULT_SCHEMA=[dbo]
GO
ALTER ROLE [db_owner] ADD MEMBER [venkatesh]
GO
ALTER ROLE [db_datawriter] ADD MEMBER [nivass_hub_sreya]
GO
ALTER ROLE [db_owner] ADD MEMBER [nivass_hub_nikitha]
GO
ALTER ROLE [db_datawriter] ADD MEMBER [nivass_hub_murali]
GO
ALTER ROLE [db_owner] ADD MEMBER [nivass_hub_backend_main_user]
GO
ALTER ROLE [db_owner] ADD MEMBER [nivass_hub_backend_main_admin]
GO
ALTER ROLE [db_owner] ADD MEMBER [manya_nivass_hub]
GO
ALTER ROLE [db_owner] ADD MEMBER [manya_nivass]
GO
ALTER ROLE [db_owner] ADD MEMBER [manohar]
GO
ALTER ROLE [db_owner] ADD MEMBER [hst_tummala]
GO
ALTER ROLE [db_owner] ADD MEMBER [hmt]
GO
