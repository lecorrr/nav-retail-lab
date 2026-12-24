-- Navision keeps bar codes as cross-references of type 3: a label's code, and the item it stands for. The table follows
-- the conventions explained in V001.
CREATE TABLE dbo.[Lab Retail$Item Cross Reference]
(
    [timestamp]                    timestamp        NOT NULL,
    [Item No_]                     nvarchar(20)     NOT NULL,
    [Variant Code]                 nvarchar(10)     NOT NULL,
    [Unit of Measure]              nvarchar(10)     NOT NULL,
    [Cross-Reference Type]         int              NOT NULL,
    [Cross-Reference Type No_]     nvarchar(30)     NOT NULL,
    [Cross-Reference No_]          nvarchar(20)     NOT NULL,
    [Description]                  nvarchar(100)    NOT NULL,
    [Discontinue Bar Code]         tinyint          NOT NULL,
    CONSTRAINT [Lab Retail$Item Cross Reference$0] PRIMARY KEY CLUSTERED
    (
        [Item No_], [Variant Code], [Unit of Measure], [Cross-Reference Type], [Cross-Reference Type No_],
        [Cross-Reference No_]
    )
);
GO

CREATE SYNONYM nav.[Item Cross Reference] FOR dbo.[Lab Retail$Item Cross Reference];
GO

-- The running totals of the item ledger, for whoever needs quantities and no money.
CREATE VIEW nav.[Item Ledger Entry Totals]
AS
SELECT
    [Item No_],
    [Posting Date],
    [Location Code],
    [Variant Code],
    [SUM$Quantity] AS [Quantity]
FROM dbo.[Lab Retail$Item Ledger Entry$VSIFT$5] WITH (NOEXPAND);
GO

-- A company that is loaded already gets its bar codes here, and every later one from sim.CreateMasterData. Numbers that
-- begin with 20 are for use inside a company, so no real product has them. The last digit is a check on the others.
INSERT INTO nav.[Item Cross Reference]
(
    [Item No_], [Variant Code], [Unit of Measure], [Cross-Reference Type], [Cross-Reference Type No_],
    [Cross-Reference No_], [Description], [Discontinue Bar Code]
)
SELECT i.[No_], N'', i.[Base Unit of Measure], 3, N'', CONCAT(N'200000', i.[No_], (10 - s.Total % 10) % 10), N'', 0
FROM nav.[Item] AS i
CROSS APPLY
    (
        SELECT SUM(d.Digit * d.Weight) AS Total
        FROM
            (
                SELECT
                    CAST(SUBSTRING(CONCAT(N'200000', i.[No_]), N, 1) AS int) AS Digit,
                    IIF(N % 2 = 0, 3, 1) AS Weight
                FROM util.Number
                WHERE N <= 12
            ) AS d
    ) AS s
WHERE i.[No_] LIKE N'1[0-9][0-9][0-9][0-9][0-9]' AND EXISTS (SELECT 1 FROM sim.LoadedCompany);
GO
