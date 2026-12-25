-- What one item has in stock and on open transfer orders at this moment, without reading its history. Web orders ask
-- for it all day long.

-- Navision keeps a receipt open until sales and shipments have used it up. So the open entries say in a few rows what
-- is left. ops.CheckLedgers makes sure every night that they agree with the sum of all entries.
CREATE VIEW nav.[Stock]
AS
SELECT
    [Item No_],
    [Variant Code],
    [Location Code],
    SUM([SUM$Remaining Quantity]) AS [Quantity]
FROM dbo.[Lab Retail$Item Ledger Entry$VSIFT$5] WITH (NOEXPAND)
WHERE [Open] = 1
GROUP BY [Item No_], [Variant Code], [Location Code];
GO

-- One more of the base application's own keys.
CREATE UNIQUE NONCLUSTERED INDEX [$3] ON dbo.[Lab Retail$Transfer Line]
([Item No_], [Variant Code], [Document No_], [Line No_]);
GO
