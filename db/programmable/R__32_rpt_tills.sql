-- The receipts of the stores against the sales in Navision's ledger. Both should be the same goods for the same money,
-- and where they are not, this says why.
--
-- The ledger has amounts without VAT and one entry a day for an item in a store, so the receipts are brought to that
-- before they are compared. A difference is then a real one and never rounding.

-- Every item in every store on every day with what the receipts say, what the ledger says, and the difference by cause.
CREATE OR ALTER FUNCTION rpt.SalesAtTheTills
(
    @FromDate      date,
    @ToDate        date,
    @LocationCode  nvarchar(10)  -- null for all stores
)
RETURNS TABLE
AS
RETURN
(
    WITH Charged AS
    (
        SELECT
            LocationCode,
            Day,
            ItemNo,
            SUM(Quantity) AS Quantity,
            SUM(Amount) AS Amount,
            CAST(SUM(Amount) * 100 / (100 + VatRate) AS decimal(19, 2)) AS WithoutVat,
            SUM(Amount) * 100 / (100 + VatRate) AS Exact
        FROM till.SoldLine
        WHERE
            Day >= @FromDate
            AND Day <= @ToDate
            AND (@LocationCode IS NULL OR LocationCode = @LocationCode)
        GROUP BY LocationCode, Day, ItemNo, VatRate
    ),
    AtTill AS
    (
        SELECT
            LocationCode, Day, ItemNo, SUM(Quantity) AS Quantity, SUM(Amount) AS Amount, SUM(WithoutVat) AS WithoutVat,
            SUM(Exact) AS Exact
        FROM Charged
        GROUP BY LocationCode, Day, ItemNo
    ),
    InLedger AS
    (
        SELECT
            [Location Code] AS LocationCode,
            CAST([Posting Date] AS date) AS Day,
            [Item No_] AS ItemNo,
            CAST(-SUM([Quantity]) AS decimal(15, 3)) AS Quantity,
            CAST(SUM([Sales Amount]) AS decimal(19, 2)) AS Amount
        FROM nav.[Value Entry Totals]
        WHERE
            [Item Ledger Entry Type] = 1
            AND [Posting Date] >= @FromDate
            AND [Posting Date] < DATEADD(DAY, 1, @ToDate)
            AND (@LocationCode IS NULL OR [Location Code] = @LocationCode)
        GROUP BY [Location Code], CAST([Posting Date] AS date), [Item No_]
    )
    SELECT
        b.LocationCode,
        b.Day,
        b.ItemNo,
        b.TillQuantity,
        b.Takings,
        b.WithoutVat,
        b.LedgerQuantity,
        b.LedgerAmount,
        CAST(IIF(b.LedgerQuantity > b.TillQuantity, c.ForPieces, 0) AS decimal(19, 2)) AS NoReceipt,
        CAST(IIF(b.LedgerQuantity < b.TillQuantity, c.ForPieces, 0) AS decimal(19, 2)) AS NotPosted,
        CAST(b.LedgerAmount - b.WithoutVat - c.ForPieces AS decimal(19, 2)) AS OtherPrice
    FROM
        (
            SELECT
                COALESCE(t.LocationCode, l.LocationCode) AS LocationCode,
                COALESCE(t.Day, l.Day) AS Day,
                COALESCE(t.ItemNo, l.ItemNo) AS ItemNo,
                COALESCE(t.Quantity, 0) AS TillQuantity,
                COALESCE(t.Amount, 0) AS Takings,
                COALESCE(t.WithoutVat, 0) AS WithoutVat,
                COALESCE(t.Exact, 0) AS Exact,
                COALESCE(l.Quantity, 0) AS LedgerQuantity,
                COALESCE(l.Amount, 0) AS LedgerAmount
            FROM AtTill AS t
            FULL JOIN InLedger AS l ON l.LocationCode = t.LocationCode AND l.Day = t.Day AND l.ItemNo = t.ItemNo
        ) AS b
    -- What the pieces that only one side has are worth: the till's price for the others, or if it sold none, what the
    -- ledger has. What is left of the difference is another price.
    CROSS APPLY
        (
            SELECT
                CASE
                    WHEN b.LedgerQuantity = b.TillQuantity THEN 0
                    WHEN b.TillQuantity = 0 THEN b.LedgerAmount - b.WithoutVat
                    ELSE CAST(b.LedgerQuantity * b.Exact / b.TillQuantity AS decimal(19, 2)) - b.WithoutVat
                END AS ForPieces
        ) AS c
);
GO

-- Store by store. "Takings" are what the goods cost with VAT, "Rounding" is what customers paid beyond that because
-- there are no small coins. "Waiting" is the number of days on which documents of a till are missing or do not agree.
CREATE OR ALTER PROCEDURE rpt.TillsAgainstLedger
    @FromDate      date,
    @ToDate        date,
    @LocationCode  nvarchar(10) = NULL  -- null for all stores
AS
BEGIN
    SET NOCOUNT ON;

    IF @FromDate IS NULL OR @ToDate IS NULL OR @FromDate > @ToDate
    BEGIN;
        THROW 52002, 'Give a period whose first day is not after its last.', 1;
    END;

    WITH Sales AS
    (
        SELECT
            LocationCode,
            SUM(Takings) AS Takings,
            SUM(WithoutVat) AS WithoutVat,
            SUM(LedgerAmount) AS LedgerAmount,
            SUM(NoReceipt) AS NoReceipt,
            SUM(NotPosted) AS NotPosted,
            SUM(OtherPrice) AS OtherPrice
        FROM rpt.SalesAtTheTills(@FromDate, @ToDate, @LocationCode)
        GROUP BY LocationCode
    ),
    Paid AS
    (
        SELECT LocationCode, COUNT(*) AS Receipts, SUM(Rounding) AS Rounding
        FROM till.ValidReceipt
        WHERE IssuedAt >= @FromDate AND IssuedAt < DATEADD(DAY, 1, @ToDate)
        GROUP BY LocationCode
    ),
    Waiting AS
    (
        SELECT LocationCode, COUNT(DISTINCT Day) AS Days
        FROM till.DayOfRegister(@FromDate, @ToDate)
        WHERE Problem IS NOT NULL
        GROUP BY LocationCode
    )
    SELECT
        s.LocationCode,
        COALESCE(p.Receipts, 0) AS Receipts,
        s.Takings,
        COALESCE(p.Rounding, 0) AS Rounding,
        s.WithoutVat,
        s.LedgerAmount AS Ledger,
        s.LedgerAmount - s.WithoutVat AS Difference,
        s.NoReceipt,
        s.NotPosted,
        s.OtherPrice,
        COALESCE(w.Days, 0) AS Waiting
    FROM Sales AS s
    LEFT JOIN Paid AS p ON p.LocationCode = s.LocationCode
    LEFT JOIN Waiting AS w ON w.LocationCode = s.LocationCode
    ORDER BY s.LocationCode
    OPTION (RECOMPILE, MAXDOP 4);
END;
GO

-- The same differences day by day. "no receipt" are goods that the ledger has and no receipt does: documents that have
-- not come, or a sale that was posted twice. "not posted" are goods on a receipt that Navision did not take.
CREATE OR ALTER PROCEDURE rpt.TillDifferences
    @FromDate      date,
    @ToDate        date,
    @LocationCode  nvarchar(10) = NULL  -- null for all stores
AS
BEGIN
    SET NOCOUNT ON;

    IF @FromDate IS NULL OR @ToDate IS NULL OR @FromDate > @ToDate
    BEGIN;
        THROW 52002, 'Give a period whose first day is not after its last.', 1;
    END;

    WITH Found AS
    (
        SELECT
            s.Day,
            s.LocationCode,
            c.Cause,
            COUNT(*) AS Items,
            SUM(s.LedgerQuantity - s.TillQuantity) AS Quantity,
            SUM(c.Amount) AS Amount,
            MIN(s.ItemNo) AS ItemNo
        FROM rpt.SalesAtTheTills(@FromDate, @ToDate, @LocationCode) AS s
        CROSS APPLY
            (VALUES ('no receipt', s.NoReceipt), ('not posted', s.NotPosted), ('other price', s.OtherPrice))
            AS c (Cause, Amount)
        WHERE c.Amount <> 0
        GROUP BY s.Day, s.LocationCode, c.Cause
    ),
    Problem AS
    (
        SELECT
            Day,
            LocationCode,
            STRING_AGG(CONCAT(N'till ', DeskNo, N': ', Problem), N', ') WITHIN GROUP (ORDER BY DeskNo) AS Problems
        FROM till.DayOfRegister(@FromDate, @ToDate)
        WHERE Problem IS NOT NULL
        GROUP BY Day, LocationCode
    )
    SELECT
        f.Day,
        f.LocationCode,
        f.Cause,
        f.Items,
        f.Quantity,
        f.Amount,
        COALESCE(p.Problems, IIF(f.Items = 1, CONCAT(f.ItemNo, N' ', i.[Description]), N'')) AS Note
    FROM Found AS f
    LEFT JOIN nav.[Item] AS i ON i.[No_] = f.ItemNo
    LEFT JOIN Problem AS p ON p.Day = f.Day AND p.LocationCode = f.LocationCode AND f.Cause = 'no receipt'
    ORDER BY f.Day, f.LocationCode, f.Cause
    OPTION (RECOMPILE, MAXDOP 4);
END;
GO
