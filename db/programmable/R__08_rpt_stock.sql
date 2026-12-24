-- Stock and its cost at the end of a day, per location and item. Transfers under way sit in the
-- in-transit location, so the total is what the company owned that evening.
CREATE OR ALTER PROCEDURE rpt.StockOnDate
    @OnDate            date,
    @LocationCode      nvarchar(10) = NULL,
    @ItemCategoryCode  nvarchar(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF @OnDate IS NULL
    BEGIN;
        THROW 52001, 'Give the day to report on.', 1;
    END;

    WITH Stock AS
    (
        SELECT
            [Location Code],
            [Item No_],
            CAST(SUM([Quantity]) AS decimal(19, 5)) AS Quantity,
            CAST(SUM([Cost Amount]) AS decimal(19, 2)) AS CostAmount
        FROM nav.[Value Entry Totals]
        WHERE
            [Posting Date] < DATEADD(DAY, 1, @OnDate)
            AND (@LocationCode IS NULL OR [Location Code] = @LocationCode)
        GROUP BY [Location Code], [Item No_]
        HAVING SUM([Quantity]) <> 0 OR SUM([Cost Amount]) <> 0
    )
    -- Outer joins: the ledger can hold entries for an item or location that is gone, and the report
    -- would rather show an empty name than leave goods out.
    SELECT
        s.[Location Code] AS LocationCode,
        l.[Name] AS LocationName,
        s.[Item No_] AS ItemNo,
        i.[Description] AS ItemDescription,
        i.[Item Category Code] AS ItemCategoryCode,
        s.Quantity,
        s.CostAmount,
        CAST(s.CostAmount / NULLIF(s.Quantity, 0) AS decimal(19, 2)) AS UnitCost
    FROM Stock AS s
    LEFT JOIN nav.[Location] AS l ON l.[Code] = s.[Location Code]
    LEFT JOIN nav.[Item] AS i ON i.[No_] = s.[Item No_]
    WHERE @ItemCategoryCode IS NULL OR i.[Item Category Code] = @ItemCategoryCode
    ORDER BY s.[Location Code], s.[Item No_]
    -- The filters are optional, so each combination deserves its own plan. The hint lets the scan use
    -- more than the one core the database allows by default.
    OPTION (RECOMPILE, MAXDOP 4);
END;
GO

-- How fast the stock turns, per item category, from the first day to the last inclusive.
--
-- Average stock is the average of the closing value of every day, not of the two ends. An amount posted
-- on a day counts for that day and every day after it, so no calendar table is needed.
CREATE OR ALTER PROCEDURE rpt.StockTurnover
    @FromDate      date,
    @ToDate        date,
    @LocationCode  nvarchar(10) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF @FromDate IS NULL OR @ToDate IS NULL OR @FromDate > @ToDate
    BEGIN;
        THROW 52002, 'Give a period whose first day is not after its last.', 1;
    END;

    DECLARE @Days int = DATEDIFF(DAY, @FromDate, @ToDate) + 1;

    -- Added up by item first, and the items looked up afterwards. That way SQL Server spreads the work over several
    -- cores. With the join first it kept to one.
    WITH ItemMovement AS
    (
        SELECT
            t.[Item No_],
            SUM(CASE WHEN t.[Posting Date] < @FromDate THEN t.[Cost Amount] ELSE 0 END) AS OpeningValue,
            SUM(t.[Cost Amount]) AS ClosingValue,
            SUM(
                CAST(t.[Cost Amount] AS decimal(19, 2))
                * CASE
                    WHEN t.[Posting Date] < @FromDate THEN @Days
                    ELSE DATEDIFF(DAY, t.[Posting Date], @ToDate) + 1
                END
            ) AS ValueDays,
            -SUM(
                CASE
                    WHEN t.[Item Ledger Entry Type] = 1 AND t.[Posting Date] >= @FromDate THEN t.[Cost Amount]
                    ELSE 0
                END
            ) AS CostOfGoodsSold,
            SUM(
                CASE
                    WHEN t.[Item Ledger Entry Type] = 1 AND t.[Posting Date] >= @FromDate THEN t.[Sales Amount]
                    ELSE 0
                END
            ) AS SalesAmount
        FROM nav.[Value Entry Totals] AS t
        WHERE
            t.[Posting Date] < DATEADD(DAY, 1, @ToDate)
            AND (@LocationCode IS NULL OR t.[Location Code] = @LocationCode)
        GROUP BY t.[Item No_]
    ),
    Movement AS
    (
        SELECT
            i.[Item Category Code] AS CategoryCode,
            CAST(SUM(m.OpeningValue) AS decimal(19, 2)) AS OpeningValue,
            CAST(SUM(m.ClosingValue) AS decimal(19, 2)) AS ClosingValue,
            CAST(SUM(m.ValueDays) AS decimal(28, 2)) AS ValueDays,
            CAST(SUM(m.CostOfGoodsSold) AS decimal(19, 2)) AS CostOfGoodsSold,
            CAST(SUM(m.SalesAmount) AS decimal(19, 2)) AS SalesAmount
        FROM ItemMovement AS m
        LEFT JOIN nav.[Item] AS i ON i.[No_] = m.[Item No_]
        GROUP BY i.[Item Category Code]
    )
    SELECT
        m.CategoryCode AS ItemCategoryCode,
        c.[Description] AS ItemCategoryName,
        m.OpeningValue,
        m.ClosingValue,
        a.AverageValue,
        m.CostOfGoodsSold,
        m.SalesAmount,
        CAST(100 * (m.SalesAmount - m.CostOfGoodsSold) / NULLIF(m.SalesAmount, 0) AS decimal(9, 1)) AS MarginPercent,
        CAST(m.CostOfGoodsSold / NULLIF(a.AverageValue, 0) * 365 / @Days AS decimal(9, 2)) AS TurnsPerYear,
        CAST(a.AverageValue / NULLIF(m.CostOfGoodsSold / @Days, 0) AS decimal(9, 1)) AS DaysOfStock
    FROM Movement AS m
    CROSS APPLY (SELECT CAST(m.ValueDays / @Days AS decimal(19, 2)) AS AverageValue) AS a
    LEFT JOIN nav.[Item Category] AS c ON c.[Code] = m.CategoryCode
    ORDER BY m.CategoryCode
    OPTION (RECOMPILE, MAXDOP 4);
END;
GO

-- What each location had when a period began, what came and went, and what was left at its end: one row per location
-- and item. Opening + purchased - sold + transferred + adjusted = closing.
CREATE OR ALTER PROCEDURE rpt.StockSheet
    @FromDate      date,
    @ToDate        date,
    @LocationCode  nvarchar(10) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF @FromDate IS NULL OR @ToDate IS NULL OR @FromDate > @ToDate
    BEGIN;
        THROW 52002, 'Give a period whose first day is not after its last.', 1;
    END;

    WITH Movement AS
    (
        SELECT
            t.[Location Code],
            t.[Item No_],
            CASE WHEN t.[Posting Date] < @FromDate THEN -1 ELSE t.[Item Ledger Entry Type] END AS Kind,  -- -1: before
            t.[Quantity],
            t.[Cost Amount]
        FROM nav.[Value Entry Totals] AS t
        WHERE
            t.[Posting Date] < DATEADD(DAY, 1, @ToDate)
            AND (@LocationCode IS NULL OR t.[Location Code] = @LocationCode)
    ),
    Sheet AS
    (
        SELECT
            [Location Code],
            [Item No_],
            CAST(SUM(CASE WHEN Kind = -1 THEN [Quantity] ELSE 0 END) AS decimal(19, 5)) AS OpeningQty,
            CAST(SUM(CASE WHEN Kind = -1 THEN [Cost Amount] ELSE 0 END) AS decimal(19, 2)) AS OpeningCost,
            CAST(SUM(CASE WHEN Kind = 0 THEN [Quantity] ELSE 0 END) AS decimal(19, 5)) AS PurchasedQty,
            CAST(-SUM(CASE WHEN Kind = 1 THEN [Quantity] ELSE 0 END) AS decimal(19, 5)) AS SoldQty,
            CAST(SUM(CASE WHEN Kind = 4 THEN [Quantity] ELSE 0 END) AS decimal(19, 5)) AS TransferredQty,
            CAST(SUM(CASE WHEN Kind NOT IN (-1, 0, 1, 4) THEN [Quantity] ELSE 0 END) AS decimal(19, 5)) AS AdjustedQty,
            CAST(SUM([Quantity]) AS decimal(19, 5)) AS ClosingQty,
            CAST(SUM([Cost Amount]) AS decimal(19, 2)) AS ClosingCost
        FROM Movement
        GROUP BY [Location Code], [Item No_]
    )
    SELECT
        s.[Location Code] AS LocationCode,
        s.[Item No_] AS ItemNo,
        i.[Description] AS ItemDescription,
        s.OpeningQty,
        s.OpeningCost,
        s.PurchasedQty,
        s.SoldQty,
        s.TransferredQty,
        s.AdjustedQty,
        s.ClosingQty,
        s.ClosingCost
    FROM Sheet AS s
    LEFT JOIN nav.[Item] AS i ON i.[No_] = s.[Item No_]
    WHERE EXISTS
        (
            SELECT 1
            FROM
                (VALUES
                    (s.OpeningQty), (s.OpeningCost), (s.PurchasedQty), (s.SoldQty), (s.TransferredQty),
                    (s.AdjustedQty), (s.ClosingCost)
                ) AS f (Figure)
            WHERE f.Figure <> 0
        )
    ORDER BY s.[Location Code], s.[Item No_]
    OPTION (RECOMPILE, MAXDOP 4);
END;
GO

-- Every movement of an item with the stock it left behind, location by location and the oldest first.
CREATE OR ALTER PROCEDURE rpt.ItemCard
    @ItemNo        nvarchar(20),
    @LocationCode  nvarchar(10) = NULL,
    @FromDate      date = NULL,
    @ToDate        date = NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF @ItemNo IS NULL
    BEGIN;
        THROW 52003, 'Give the item to show.', 1;
    END;

    WITH Movement AS
    (
        SELECT
            [Location Code],
            [Posting Date],
            [Entry No_],
            [Entry Type],
            [Document No_],
            [Quantity],
            SUM([Quantity]) OVER
                (PARTITION BY [Location Code] ORDER BY [Posting Date], [Entry No_] ROWS UNBOUNDED PRECEDING) AS Balance
        FROM nav.[Item Ledger Entry]
        WHERE
            [Item No_] = @ItemNo
            AND (@LocationCode IS NULL OR [Location Code] = @LocationCode)
            AND (@ToDate IS NULL OR [Posting Date] < DATEADD(DAY, 1, @ToDate))
    )
    SELECT
        [Location Code] AS LocationCode,
        CAST([Posting Date] AS date) AS PostingDate,
        [Entry No_] AS EntryNo,
        CASE [Entry Type]
            WHEN 0 THEN 'purchase'
            WHEN 1 THEN 'sale'
            WHEN 2 THEN 'surplus'
            WHEN 3 THEN 'shortage'
            WHEN 4 THEN 'transfer'
            ELSE 'other'
        END AS EntryType,
        [Document No_] AS DocumentNo,
        CAST([Quantity] AS decimal(19, 5)) AS Quantity,
        CAST(Balance AS decimal(19, 5)) AS Balance
    FROM Movement
    -- Cut out only here: the balance has to start with the first entry there ever was.
    WHERE @FromDate IS NULL OR [Posting Date] >= @FromDate
    ORDER BY [Location Code], [Posting Date], [Entry No_]
    -- One item has a dozen entries and the next has thousands, so each call gets a plan of its own.
    OPTION (RECOMPILE);
END;
GO
