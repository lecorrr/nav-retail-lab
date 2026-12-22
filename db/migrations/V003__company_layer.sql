-- The company name is part of every Navision table name, so code that names the tables directly
-- works for one company only. Everything written for this lab goes through the nav schema instead:
-- this file is the only place that knows the company, and pointing it at another one moves all of it.
CREATE SCHEMA nav;
GO

CREATE SYNONYM nav.[Location] FOR dbo.[Lab Retail$Location];
CREATE SYNONYM nav.[Vendor] FOR dbo.[Lab Retail$Vendor];
CREATE SYNONYM nav.[Item Category] FOR dbo.[Lab Retail$Item Category];
CREATE SYNONYM nav.[Item] FOR dbo.[Lab Retail$Item];
CREATE SYNONYM nav.[Stockkeeping Unit] FOR dbo.[Lab Retail$Stockkeeping Unit];
CREATE SYNONYM nav.[Transfer Header] FOR dbo.[Lab Retail$Transfer Header];
CREATE SYNONYM nav.[Transfer Line] FOR dbo.[Lab Retail$Transfer Line];
CREATE SYNONYM nav.[Item Ledger Entry] FOR dbo.[Lab Retail$Item Ledger Entry];
CREATE SYNONYM nav.[Value Entry] FOR dbo.[Lab Retail$Value Entry];
GO

-- NOEXPAND makes every edition read the stored totals. Without it only Enterprise and Developer
-- match an indexed view on their own; Standard expands it back into the whole ledger.
CREATE VIEW nav.[Value Entry Totals]
AS
SELECT
    [Item No_],
    [Posting Date],
    [Item Ledger Entry Type],
    [Location Code],
    [Variant Code],
    [SUM$Item Ledger Entry Quantity] AS [Quantity],
    [SUM$Cost Amount (Actual)] AS [Cost Amount],
    [SUM$Sales Amount (Actual)] AS [Sales Amount]
FROM dbo.[Lab Retail$Value Entry$VSIFT$3] WITH (NOEXPAND);
GO
