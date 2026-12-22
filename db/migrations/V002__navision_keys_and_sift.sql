-- Navision's secondary keys. Navision numbers a table's keys from 0 (the primary key), names the
-- index [$<number>] and makes it unique by adding the primary key fields at the end. The numbers are
-- the base application's own, so the gaps are keys this lab leaves out.

CREATE UNIQUE NONCLUSTERED INDEX [$4] ON dbo.[Lab Retail$Item] ([Vendor No_], [No_]);

CREATE UNIQUE NONCLUSTERED INDEX [$2] ON dbo.[Lab Retail$Stockkeeping Unit]
([Item No_], [Location Code], [Variant Code]);

CREATE UNIQUE NONCLUSTERED INDEX [$4] ON dbo.[Lab Retail$Transfer Line]
([Transfer-to Code], [Receipt Date], [Item No_], [Variant Code], [Document No_], [Line No_]);

CREATE UNIQUE NONCLUSTERED INDEX [$5] ON dbo.[Lab Retail$Transfer Line]
([Transfer-from Code], [Shipment Date], [Item No_], [Variant Code], [Document No_], [Line No_]);

CREATE UNIQUE NONCLUSTERED INDEX [$2] ON dbo.[Lab Retail$Item Ledger Entry]
([Item No_], [Posting Date], [Entry No_]);

CREATE UNIQUE NONCLUSTERED INDEX [$5] ON dbo.[Lab Retail$Item Ledger Entry]
([Item No_], [Open], [Variant Code], [Positive], [Location Code], [Posting Date], [Entry No_]);

CREATE UNIQUE NONCLUSTERED INDEX [$8] ON dbo.[Lab Retail$Item Ledger Entry]
([Document No_], [Document Type], [Document Line No_], [Entry No_]);

CREATE UNIQUE NONCLUSTERED INDEX [$1] ON dbo.[Lab Retail$Value Entry]
([Item Ledger Entry No_], [Entry Type], [Entry No_]);

CREATE UNIQUE NONCLUSTERED INDEX [$3] ON dbo.[Lab Retail$Value Entry]
(
    [Item No_], [Posting Date], [Item Ledger Entry Type], [Entry Type], [Variance Type],
    [Item Charge No_], [Location Code], [Variant Code], [Entry No_]
);

CREATE UNIQUE NONCLUSTERED INDEX [$5] ON dbo.[Lab Retail$Value Entry] ([Document No_], [Entry No_]);
GO

-- SIFT (SumIndexField Technology): a key's running totals, which Navision keeps as an indexed view
-- named after the key. SQL Server maintains it on every insert, so each one is paid for by posting.
CREATE VIEW dbo.[Lab Retail$Item Ledger Entry$VSIFT$5]
WITH SCHEMABINDING
AS
SELECT
    [Item No_],
    [Open],
    [Variant Code],
    [Positive],
    [Location Code],
    [Posting Date],
    COUNT_BIG(*) AS [$Cnt],
    SUM([Quantity]) AS [SUM$Quantity],
    SUM([Remaining Quantity]) AS [SUM$Remaining Quantity]
FROM dbo.[Lab Retail$Item Ledger Entry]
GROUP BY [Item No_], [Open], [Variant Code], [Positive], [Location Code], [Posting Date];
GO

CREATE UNIQUE CLUSTERED INDEX [VSIFTIDX] ON dbo.[Lab Retail$Item Ledger Entry$VSIFT$5]
([Item No_], [Open], [Variant Code], [Positive], [Location Code], [Posting Date]);
GO

CREATE VIEW dbo.[Lab Retail$Value Entry$VSIFT$3]
WITH SCHEMABINDING
AS
SELECT
    [Item No_],
    [Posting Date],
    [Item Ledger Entry Type],
    [Entry Type],
    [Variance Type],
    [Item Charge No_],
    [Location Code],
    [Variant Code],
    COUNT_BIG(*) AS [$Cnt],
    SUM([Invoiced Quantity]) AS [SUM$Invoiced Quantity],
    SUM([Sales Amount (Expected)]) AS [SUM$Sales Amount (Expected)],
    SUM([Sales Amount (Actual)]) AS [SUM$Sales Amount (Actual)],
    SUM([Cost Amount (Expected)]) AS [SUM$Cost Amount (Expected)],
    SUM([Cost Amount (Actual)]) AS [SUM$Cost Amount (Actual)],
    SUM([Cost Amount (Non-Invtbl_)]) AS [SUM$Cost Amount (Non-Invtbl_)],
    SUM([Purchase Amount (Actual)]) AS [SUM$Purchase Amount (Actual)],
    SUM([Expected Cost Posted to G_L]) AS [SUM$Expected Cost Posted to G_L],
    SUM([Cost Posted to G_L]) AS [SUM$Cost Posted to G_L],
    SUM([Item Ledger Entry Quantity]) AS [SUM$Item Ledger Entry Quantity]
FROM dbo.[Lab Retail$Value Entry]
GROUP BY
    [Item No_], [Posting Date], [Item Ledger Entry Type], [Entry Type], [Variance Type],
    [Item Charge No_], [Location Code], [Variant Code];
GO

CREATE UNIQUE CLUSTERED INDEX [VSIFTIDX] ON dbo.[Lab Retail$Value Entry$VSIFT$3]
(
    [Item No_], [Posting Date], [Item Ledger Entry Type], [Entry Type], [Variance Type],
    [Item Charge No_], [Location Code], [Variant Code]
);
GO
