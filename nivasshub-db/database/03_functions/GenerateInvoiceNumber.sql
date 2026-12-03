/****** Object:  UserDefinedFunction [dbo].[GenerateInvoiceNumber]    Script Date: 12/3/2026 9:34:51 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
-- =============================================================================
-- Function   : dbo.GenerateInvoiceNumber
-- Author     : Venkata Ramana
-- Created    : 17/08/2026
-- Created By : Venkata Ramana
-- Purpose    : Builds an invoice number string in the format:
--                  NIV_<YYYYMMDD>_<UserId>_<SocietyId>
--              Example: NIV_20260817_1024_57
--
-- Params     : @UserId    - BIGINT, ID of the user the invoice is issued to
--              @SocietyId - BIGINT, ID of the society/organization
--
-- Notes      : - This function is NON-DETERMINISTIC (uses GETDATE()), so it
--                cannot be used in indexed views, computed persisted columns,
--                or as part of an index key.
--              - Uniqueness is NOT guaranteed by date + IDs alone: if the same
--                user/society pair generates more than one invoice on the same
--                calendar day, this will produce a DUPLICATE invoice number.
--                If strict uniqueness is required, add a time component
--                (e.g. HHMMSS via SYSDATETIME) or, better, an actual
--                SEQUENCE/IDENTITY value.
-- =============================================================================
CREATE FUNCTION [dbo].[GenerateInvoiceNumber]
(
    @UserId    BIGINT,
    @SocietyId BIGINT
)
RETURNS VARCHAR(64)          -- widened from 50 to safely fit worst-case BIGINT lengths
AS
BEGIN
    DECLARE @InvoiceNumber VARCHAR(64);
    DECLARE @CurrentDate   DATETIME = GETDATE();
    -- Style 112 = ISO YYYYMMDD, e.g. 20260817.
    SET @InvoiceNumber =
        'NIV_'
        + CONVERT(VARCHAR(8), @CurrentDate, 112)
        + CONVERT(VARCHAR(20), @UserId)
        + RIGHT('0' + CONVERT(VARCHAR(2), MONTH(@CurrentDate)), 2)
        + RIGHT('0' + CONVERT(VARCHAR(2), DAY(@CurrentDate)), 2)
        + CONVERT(VARCHAR(20), @SocietyId);
    RETURN @InvoiceNumber;
END;
GO
