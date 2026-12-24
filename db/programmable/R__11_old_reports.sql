-- The reports as they used to be written: with loops, cursors, a function for every row and NOLOCK. They were made for
-- this lab, in the manner of those that gather in a Navision database over the years, and they return the same rows as
-- their namesakes in rpt. docs/tuning.md has what is wrong with each. Nothing here is an example to follow.

CREATE OR ALTER FUNCTION old.StockQuantity
(
    @ItemNo        nvarchar(20),
    @LocationCode  nvarchar(10),
    @OnDate        datetime
)
RETURNS decimal(38, 20)
AS
BEGIN
    DECLARE @Quantity decimal(38, 20);

    SELECT @Quantity = SUM([Quantity])
    FROM nav.[Item Ledger Entry] WITH (NOLOCK)
    WHERE [Item No_] = @ItemNo AND [Location Code] = @LocationCode AND [Posting Date] <= @OnDate;

    RETURN ISNULL(@Quantity, 0);
END;
GO

CREATE OR ALTER FUNCTION old.StockCost
(
    @ItemNo        nvarchar(20),
    @LocationCode  nvarchar(10),
    @OnDate        datetime
)
RETURNS decimal(38, 20)
AS
BEGIN
    DECLARE @Cost decimal(38, 20);

    SELECT @Cost = SUM([Cost Amount (Actual)])
    FROM nav.[Value Entry] WITH (NOLOCK)
    WHERE [Item No_] = @ItemNo AND [Location Code] = @LocationCode AND [Posting Date] <= @OnDate;

    RETURN ISNULL(@Cost, 0);
END;
GO

-- Asks the functions above about every item in every location.
CREATE OR ALTER PROCEDURE old.StockOnDate
    @OnDate            datetime,
    @LocationCode      nvarchar(10) = NULL,
    @ItemCategoryCode  nvarchar(20) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        l.[Code] AS LocationCode,
        l.[Name] AS LocationName,
        i.[No_] AS ItemNo,
        i.[Description] AS ItemDescription,
        i.[Item Category Code] AS ItemCategoryCode,
        CAST(old.StockQuantity(i.[No_], l.[Code], @OnDate) AS decimal(19, 5)) AS Quantity,
        CAST(old.StockCost(i.[No_], l.[Code], @OnDate) AS decimal(19, 2)) AS CostAmount,
        CAST(
            old.StockCost(i.[No_], l.[Code], @OnDate) / NULLIF(old.StockQuantity(i.[No_], l.[Code], @OnDate), 0)
            AS decimal(19, 2)
        ) AS UnitCost
    FROM nav.[Item] AS i
    CROSS JOIN nav.[Location] AS l
    WHERE
        (old.StockQuantity(i.[No_], l.[Code], @OnDate) <> 0 OR old.StockCost(i.[No_], l.[Code], @OnDate) <> 0)
        AND (@LocationCode IS NULL OR l.[Code] = @LocationCode)
        AND (@ItemCategoryCode IS NULL OR i.[Item Category Code] = @ItemCategoryCode)
    ORDER BY l.[Code], i.[No_];
END;
GO

-- Adds up the whole ledger once for every day of the period.
CREATE OR ALTER PROCEDURE old.StockTurnover
    @FromDate      datetime,
    @ToDate        datetime,
    @LocationCode  nvarchar(10) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Days int = DATEDIFF(DAY, @FromDate, @ToDate) + 1;
    DECLARE @DayBefore datetime = DATEADD(DAY, -1, @FromDate);
    DECLARE @Day datetime = @DayBefore;
    DECLARE @DayValue TABLE (Day datetime, CategoryCode nvarchar(20), StockValue decimal(19, 2));
    DECLARE @Sold TABLE (CategoryCode nvarchar(20), CostAmount decimal(19, 2), SalesAmount decimal(19, 2));

    WHILE @Day <= @ToDate
    BEGIN
        INSERT INTO @DayValue (Day, CategoryCode, StockValue)
        SELECT @Day, i.[Item Category Code], SUM(v.[Cost Amount (Actual)])
        FROM nav.[Value Entry] AS v WITH (NOLOCK)
        INNER JOIN nav.[Item] AS i WITH (NOLOCK) ON i.[No_] = v.[Item No_]
        WHERE v.[Posting Date] <= @Day AND (@LocationCode IS NULL OR v.[Location Code] = @LocationCode)
        GROUP BY i.[Item Category Code];

        SET @Day = DATEADD(DAY, 1, @Day);
    END;

    INSERT INTO @Sold (CategoryCode, CostAmount, SalesAmount)
    SELECT i.[Item Category Code], -SUM(v.[Cost Amount (Actual)]), SUM(v.[Sales Amount (Actual)])
    FROM nav.[Value Entry] AS v WITH (NOLOCK)
    INNER JOIN nav.[Item] AS i WITH (NOLOCK) ON i.[No_] = v.[Item No_]
    WHERE
        v.[Item Ledger Entry Type] = 1
        AND v.[Posting Date] BETWEEN @FromDate AND @ToDate
        AND (@LocationCode IS NULL OR v.[Location Code] = @LocationCode)
    GROUP BY i.[Item Category Code];

    SELECT
        d.CategoryCode AS ItemCategoryCode,
        c.[Description] AS ItemCategoryName,
        ISNULL(o.StockValue, 0) AS OpeningValue,
        d.StockValue AS ClosingValue,
        a.AverageValue,
        s.Cost AS CostOfGoodsSold,
        s.Amount AS SalesAmount,
        CAST(100 * (s.Amount - s.Cost) / NULLIF(s.Amount, 0) AS decimal(9, 1)) AS MarginPercent,
        CAST(s.Cost / NULLIF(a.AverageValue, 0) * 365 / @Days AS decimal(9, 2)) AS TurnsPerYear,
        CAST(a.AverageValue / NULLIF(s.Cost / @Days, 0) AS decimal(9, 1)) AS DaysOfStock
    FROM @DayValue AS d
    INNER JOIN
        (
            SELECT CategoryCode, CAST(SUM(StockValue) / @Days AS decimal(19, 2)) AS AverageValue
            FROM @DayValue
            WHERE Day >= @FromDate
            GROUP BY CategoryCode
        ) AS a ON a.CategoryCode = d.CategoryCode
    LEFT JOIN @DayValue AS o ON o.CategoryCode = d.CategoryCode AND o.Day = @DayBefore
    LEFT JOIN @Sold AS t ON t.CategoryCode = d.CategoryCode
    LEFT JOIN nav.[Item Category] AS c ON c.[Code] = d.CategoryCode
    CROSS APPLY (SELECT ISNULL(t.CostAmount, 0) AS Cost, ISNULL(t.SalesAmount, 0) AS Amount) AS s
    WHERE d.Day = @ToDate
    ORDER BY d.CategoryCode;
END;
GO

-- Goes through the goods with a cursor and runs one query for every figure.
CREATE OR ALTER PROCEDURE old.StockSheet
    @FromDate      datetime,
    @ToDate        datetime,
    @LocationCode  nvarchar(10) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Location nvarchar(10), @ItemNo nvarchar(20);
    DECLARE @OpeningQty decimal(19, 5), @PurchasedQty decimal(19, 5), @SoldQty decimal(19, 5);
    DECLARE @TransferredQty decimal(19, 5), @AdjustedQty decimal(19, 5);
    DECLARE @OpeningCost decimal(19, 2), @ClosingCost decimal(19, 2);
    DECLARE @Sheet TABLE
    (
        LocationCode    nvarchar(10),
        ItemNo          nvarchar(20),
        OpeningQty      decimal(19, 5),
        OpeningCost     decimal(19, 2),
        PurchasedQty    decimal(19, 5),
        SoldQty         decimal(19, 5),
        TransferredQty  decimal(19, 5),
        AdjustedQty     decimal(19, 5),
        ClosingCost     decimal(19, 2)
    );

    DECLARE Goods CURSOR FOR
        SELECT DISTINCT [Location Code], [Item No_]
        FROM nav.[Item Ledger Entry] WITH (NOLOCK)
        WHERE @LocationCode IS NULL OR [Location Code] = @LocationCode;
    OPEN Goods;
    FETCH NEXT FROM Goods INTO @Location, @ItemNo;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SELECT @OpeningQty = ISNULL(SUM([Quantity]), 0)
        FROM nav.[Item Ledger Entry] WITH (NOLOCK)
        WHERE [Item No_] = @ItemNo AND [Location Code] = @Location AND [Posting Date] < @FromDate;

        SELECT @PurchasedQty = ISNULL(SUM([Quantity]), 0)
        FROM nav.[Item Ledger Entry] WITH (NOLOCK)
        WHERE
            [Item No_] = @ItemNo AND [Location Code] = @Location AND [Entry Type] = 0
            AND [Posting Date] BETWEEN @FromDate AND @ToDate;

        SELECT @SoldQty = ISNULL(-SUM([Quantity]), 0)
        FROM nav.[Item Ledger Entry] WITH (NOLOCK)
        WHERE
            [Item No_] = @ItemNo AND [Location Code] = @Location AND [Entry Type] = 1
            AND [Posting Date] BETWEEN @FromDate AND @ToDate;

        SELECT @TransferredQty = ISNULL(SUM([Quantity]), 0)
        FROM nav.[Item Ledger Entry] WITH (NOLOCK)
        WHERE
            [Item No_] = @ItemNo AND [Location Code] = @Location AND [Entry Type] = 4
            AND [Posting Date] BETWEEN @FromDate AND @ToDate;

        SELECT @AdjustedQty = ISNULL(SUM([Quantity]), 0)
        FROM nav.[Item Ledger Entry] WITH (NOLOCK)
        WHERE
            [Item No_] = @ItemNo AND [Location Code] = @Location AND [Entry Type] NOT IN (0, 1, 4)
            AND [Posting Date] BETWEEN @FromDate AND @ToDate;

        SELECT @OpeningCost = ISNULL(SUM([Cost Amount (Actual)]), 0)
        FROM nav.[Value Entry] WITH (NOLOCK)
        WHERE [Item No_] = @ItemNo AND [Location Code] = @Location AND [Posting Date] < @FromDate;

        SELECT @ClosingCost = ISNULL(SUM([Cost Amount (Actual)]), 0)
        FROM nav.[Value Entry] WITH (NOLOCK)
        WHERE [Item No_] = @ItemNo AND [Location Code] = @Location AND [Posting Date] <= @ToDate;

        IF @OpeningQty <> 0 OR @OpeningCost <> 0 OR @PurchasedQty <> 0 OR @SoldQty <> 0 OR @TransferredQty <> 0
            OR @AdjustedQty <> 0 OR @ClosingCost <> 0
            INSERT INTO @Sheet
            VALUES
                (
                    @Location, @ItemNo, @OpeningQty, @OpeningCost, @PurchasedQty, @SoldQty, @TransferredQty,
                    @AdjustedQty, @ClosingCost
                );

        FETCH NEXT FROM Goods INTO @Location, @ItemNo;
    END;
    CLOSE Goods;
    DEALLOCATE Goods;

    SELECT
        s.LocationCode,
        s.ItemNo,
        i.[Description] AS ItemDescription,
        s.OpeningQty,
        s.OpeningCost,
        s.PurchasedQty,
        s.SoldQty,
        s.TransferredQty,
        s.AdjustedQty,
        CAST(s.OpeningQty + s.PurchasedQty - s.SoldQty + s.TransferredQty + s.AdjustedQty AS decimal(19, 5))
            AS ClosingQty,
        s.ClosingCost
    FROM @Sheet AS s
    LEFT JOIN nav.[Item] AS i ON i.[No_] = s.ItemNo
    ORDER BY s.LocationCode, s.ItemNo;
END;
GO

-- Takes the item for a number, and adds up the balance from the beginning again on every line.
CREATE OR ALTER PROCEDURE old.ItemCard
    @ItemNo        int,
    @LocationCode  nvarchar(10) = NULL,
    @FromDate      datetime = NULL,
    @ToDate        datetime = NULL
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        e.[Location Code] AS LocationCode,
        CAST(e.[Posting Date] AS date) AS PostingDate,
        e.[Entry No_] AS EntryNo,
        CASE e.[Entry Type]
            WHEN 0 THEN 'purchase'
            WHEN 1 THEN 'sale'
            WHEN 2 THEN 'surplus'
            WHEN 3 THEN 'shortage'
            WHEN 4 THEN 'transfer'
            ELSE 'other'
        END AS EntryType,
        e.[Document No_] AS DocumentNo,
        CAST(e.[Quantity] AS decimal(19, 5)) AS Quantity,
        CAST(
            (
                SELECT SUM(b.[Quantity])
                FROM nav.[Item Ledger Entry] AS b WITH (NOLOCK)
                WHERE
                    b.[Item No_] = e.[Item No_]
                    AND b.[Location Code] = e.[Location Code]
                    AND (
                        b.[Posting Date] < e.[Posting Date]
                        OR (b.[Posting Date] = e.[Posting Date] AND b.[Entry No_] <= e.[Entry No_])
                    )
            ) AS decimal(19, 5)
        ) AS Balance
    FROM nav.[Item Ledger Entry] AS e WITH (NOLOCK)
    WHERE
        e.[Item No_] = @ItemNo
        AND (@LocationCode IS NULL OR e.[Location Code] = @LocationCode)
        AND (@FromDate IS NULL OR e.[Posting Date] >= @FromDate)
        AND (@ToDate IS NULL OR e.[Posting Date] <= @ToDate)
    ORDER BY e.[Location Code], e.[Posting Date], e.[Entry No_];
END;
GO

-- Finds an item's place by counting the items that sold better, in a table variable without an index.
CREATE OR ALTER PROCEDURE old.BestSellers
    @FromDate      datetime,
    @ToDate        datetime,
    @Places        int = 10,
    @LocationCode  nvarchar(10) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Sales TABLE
    (
        LocationCode  nvarchar(10),
        ItemNo        nvarchar(20),
        SoldQty       decimal(19, 5),
        SalesAmount   decimal(19, 2)
    );

    INSERT INTO @Sales (LocationCode, ItemNo, SoldQty, SalesAmount)
    SELECT [Location Code], [Item No_], -SUM([Item Ledger Entry Quantity]), SUM([Sales Amount (Actual)])
    FROM nav.[Value Entry] WITH (NOLOCK)
    WHERE
        [Item Ledger Entry Type] = 1
        AND [Posting Date] BETWEEN @FromDate AND @ToDate
        AND (@LocationCode IS NULL OR [Location Code] = @LocationCode)
    GROUP BY [Location Code], [Item No_];

    SELECT
        s.LocationCode,
        1 + (
            SELECT COUNT(*) FROM @Sales AS better
            WHERE better.LocationCode = s.LocationCode AND better.SalesAmount > s.SalesAmount
        ) AS Place,
        s.ItemNo,
        i.[Description] AS ItemDescription,
        s.SoldQty,
        s.SalesAmount,
        CAST(
            100 * s.SalesAmount
            / NULLIF((SELECT SUM(a.SalesAmount) FROM @Sales AS a WHERE a.LocationCode = s.LocationCode), 0)
            AS decimal(9, 2)
        ) AS SharePercent
    FROM @Sales AS s
    LEFT JOIN nav.[Item] AS i ON i.[No_] = s.ItemNo
    WHERE
        (
            SELECT COUNT(*) FROM @Sales AS better
            WHERE better.LocationCode = s.LocationCode AND better.SalesAmount > s.SalesAmount
        ) < @Places
    ORDER BY s.LocationCode, Place, s.ItemNo;
END;
GO
