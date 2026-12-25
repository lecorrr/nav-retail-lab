-- The last day that has sales. A report on a month that is not over yet goes up to this day.
CREATE OR ALTER PROCEDURE rpt.LastDayOfSales
AS
BEGIN
    SET NOCOUNT ON;

    SELECT CAST(MAX([Posting Date]) AS date) AS LastDay
    FROM nav.[Value Entry Totals]
    WHERE [Item Ledger Entry Type] = 1;
END;
GO

-- What sold best in each store in a period, by sales without VAT. Items with equal sales share a place.
CREATE OR ALTER PROCEDURE rpt.BestSellers
    @FromDate      date,
    @ToDate        date,
    @Places        int = 10,
    @LocationCode  nvarchar(10) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF @FromDate IS NULL OR @ToDate IS NULL OR @FromDate > @ToDate
    BEGIN;
        THROW 52002, 'Give a period whose first day is not after its last.', 1;
    END;
    IF @Places IS NULL OR @Places < 1
    BEGIN;
        THROW 52004, 'Ask for one place at least.', 1;
    END;

    WITH Sales AS
    (
        SELECT
            [Location Code],
            [Item No_],
            CAST(-SUM([Quantity]) AS decimal(19, 5)) AS SoldQty,
            CAST(SUM([Sales Amount]) AS decimal(19, 2)) AS SalesAmount
        FROM nav.[Value Entry Totals]
        WHERE
            [Item Ledger Entry Type] = 1
            AND [Posting Date] >= @FromDate
            AND [Posting Date] < DATEADD(DAY, 1, @ToDate)
            AND (@LocationCode IS NULL OR [Location Code] = @LocationCode)
        GROUP BY [Location Code], [Item No_]
    ),
    Ranked AS
    (
        SELECT
            [Location Code],
            [Item No_],
            SoldQty,
            SalesAmount,
            CAST(RANK() OVER (PARTITION BY [Location Code] ORDER BY SalesAmount DESC) AS int) AS Place,
            SUM(SalesAmount) OVER (PARTITION BY [Location Code]) AS StoreAmount
        FROM Sales
    )
    SELECT
        r.[Location Code] AS LocationCode,
        r.Place,
        r.[Item No_] AS ItemNo,
        i.[Description] AS ItemDescription,
        r.SoldQty,
        r.SalesAmount,
        CAST(100 * r.SalesAmount / NULLIF(r.StoreAmount, 0) AS decimal(9, 2)) AS SharePercent
    FROM Ranked AS r
    LEFT JOIN nav.[Item] AS i ON i.[No_] = r.[Item No_]
    WHERE r.Place <= @Places
    ORDER BY r.[Location Code], r.Place, r.[Item No_]
    OPTION (RECOMPILE, MAXDOP 4);
END;
GO
