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

    WITH Movement AS
    (
        SELECT
            i.[Item Category Code] AS CategoryCode,
            CAST(SUM(CASE WHEN t.[Posting Date] < @FromDate THEN t.[Cost Amount] ELSE 0 END) AS decimal(19, 2))
                AS OpeningValue,
            CAST(SUM(t.[Cost Amount]) AS decimal(19, 2)) AS ClosingValue,
            CAST(SUM(
                CAST(t.[Cost Amount] AS decimal(19, 2))
                * CASE
                    WHEN t.[Posting Date] < @FromDate THEN @Days
                    ELSE DATEDIFF(DAY, t.[Posting Date], @ToDate) + 1
                END
            ) AS decimal(28, 2)) AS ValueDays,
            CAST(-SUM(
                CASE
                    WHEN t.[Item Ledger Entry Type] = 1 AND t.[Posting Date] >= @FromDate THEN t.[Cost Amount]
                    ELSE 0
                END
            ) AS decimal(19, 2)) AS CostOfGoodsSold,
            CAST(SUM(
                CASE
                    WHEN t.[Item Ledger Entry Type] = 1 AND t.[Posting Date] >= @FromDate THEN t.[Sales Amount]
                    ELSE 0
                END
            ) AS decimal(19, 2)) AS SalesAmount
        FROM nav.[Value Entry Totals] AS t
        LEFT JOIN nav.[Item] AS i ON i.[No_] = t.[Item No_]
        WHERE
            t.[Posting Date] < DATEADD(DAY, 1, @ToDate)
            AND (@LocationCode IS NULL OR t.[Location Code] = @LocationCode)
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
