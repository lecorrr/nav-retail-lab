-- ABC says how much an item brings in, and XYZ how steadily it sells.
--
-- ABC   The items by their sales, the largest first. A are those that make the first 80 percent, B the next 15, C the
--       rest. N was in stock and sold nothing.
-- XYZ   How far the sales of a week are from what was to be expected: the standard deviation in percent of an average
--       week. X stays within 25 percent, Y within 50, Z is above. Below eight weeks there is no class.
--
-- Expected is an average week of the item, times what the season did to the other items of its category. Without that
-- every toy would be unsteady because of December. Weeks in which no place had the item to sell do not count.
CREATE OR ALTER PROCEDURE rpt.AbcXyz
    @ToDate            date,               -- the last day of the last week
    @Weeks             int = 26,
    @LocationCode      nvarchar(10) = NULL,
    @ItemCategoryCode  nvarchar(20) = NULL,
    @By                varchar(10) = 'sales',  -- or margin
    @XUpTo             decimal(5, 1) = 25,
    @YUpTo             decimal(5, 1) = 50
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @FewestWeeks int = 8;

    IF @ToDate IS NULL
    BEGIN;
        THROW 52001, 'Give the day to report on.', 1;
    END;
    IF @Weeks IS NULL OR @Weeks NOT BETWEEN @FewestWeeks AND 104
    BEGIN;
        THROW 52008, 'Take 8 to 104 weeks. Fewer do not show how steady something is.', 1;
    END;
    IF @By IS NULL OR @By NOT IN ('sales', 'margin')
    BEGIN;
        THROW 52009, 'Sort by sales or by margin.', 1;
    END;

    DECLARE @FirstDay date = DATEADD(DAY, 1 - 7 * @Weeks, @ToDate), @NextDay date = DATEADD(DAY, 1, @ToDate);

    CREATE TABLE #Place
    (
        ItemNo        nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        LocationCode  nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        IsAsked       bit             NOT NULL,  -- 0 is read for the season only
        Quantity      decimal(19, 5)  NOT NULL,
        CostAmount    decimal(19, 2)  NOT NULL,
        SoldQty       decimal(19, 5)  NOT NULL,
        SalesAmount   decimal(19, 2)  NOT NULL,
        MarginAmount  decimal(19, 2)  NOT NULL,
        PRIMARY KEY (ItemNo, LocationCode)
    );
    INSERT INTO #Place (ItemNo, LocationCode, IsAsked, Quantity, CostAmount, SoldQty, SalesAmount, MarginAmount)
    SELECT
        t.[Item No_],
        t.[Location Code],
        IIF(@LocationCode IS NULL OR t.[Location Code] = @LocationCode, 1, 0),
        SUM(t.[Quantity]),
        SUM(t.[Cost Amount]),
        -SUM(s.IsSale * t.[Quantity]),
        SUM(s.IsSale * t.[Sales Amount]),
        SUM(s.IsSale * (t.[Sales Amount] + t.[Cost Amount]))
    FROM nav.[Value Entry Totals] AS t
    CROSS APPLY (SELECT IIF(t.[Item Ledger Entry Type] = 1 AND t.[Posting Date] >= @FirstDay, 1, 0) AS IsSale) AS s
    WHERE t.[Posting Date] < @NextDay
    GROUP BY t.[Item No_], t.[Location Code]
    OPTION (RECOMPILE, MAXDOP 4);

    -- Every item in every week, in the places that sell it.
    CREATE TABLE #Week
    (
        ItemNo        nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        WeekNo        int             NOT NULL,
        SoldQty       decimal(19, 5)  NOT NULL,
        WasThere      int             NOT NULL,
        ChainSoldQty  decimal(19, 5)  NOT NULL,
        ChainWasThere int             NOT NULL,
        PRIMARY KEY (ItemNo, WeekNo)
    );
    WITH Movement AS
    (
        SELECT
            t.[Item No_] AS ItemNo,
            t.[Location Code] AS LocationCode,
            DATEDIFF(DAY, @FirstDay, t.[Posting Date]) / 7 + 1 AS WeekNo,
            SUM(t.[Quantity]) AS NetQty,
            -SUM(IIF(t.[Item Ledger Entry Type] = 1, t.[Quantity], 0)) AS SoldQty
        FROM nav.[Value Entry Totals] AS t
        WHERE t.[Posting Date] >= @FirstDay AND t.[Posting Date] < @NextDay
        GROUP BY t.[Item No_], t.[Location Code], DATEDIFF(DAY, @FirstDay, t.[Posting Date]) / 7 + 1
    ),
    PlaceWeek AS
    (
        SELECT
            p.ItemNo,
            p.IsAsked,
            n.N AS WeekNo,
            COALESCE(m.SoldQty, 0) AS SoldQty,
            -- Something moved, or lay there: the stock of the week, walked back from the end of the period.
            IIF(
                m.ItemNo IS NOT NULL OR p.Quantity > SUM(COALESCE(m.NetQty, 0)) OVER
                    (PARTITION BY p.ItemNo, p.LocationCode ORDER BY n.N DESC ROWS UNBOUNDED PRECEDING), 1, 0
            ) AS WasThere
        FROM #Place AS p
        INNER JOIN util.Number AS n ON n.N <= @Weeks
        LEFT JOIN Movement AS m ON m.ItemNo = p.ItemNo AND m.LocationCode = p.LocationCode AND m.WeekNo = n.N
        WHERE p.SoldQty > 0
    )
    INSERT INTO #Week (ItemNo, WeekNo, SoldQty, WasThere, ChainSoldQty, ChainWasThere)
    SELECT ItemNo, WeekNo, SUM(IsAsked * SoldQty), MAX(IsAsked * WasThere), SUM(SoldQty), MAX(WasThere)
    FROM PlaceWeek
    GROUP BY ItemNo, WeekNo
    OPTION (RECOMPILE, MAXDOP 4);

    WITH ItemWeek AS
    (
        SELECT
            w.ItemNo,
            w.WeekNo,
            w.SoldQty,
            w.WasThere,
            i.[Item Category Code] AS CategoryCode,
            w.ChainSoldQty,
            w.ChainWasThere * SUM(w.ChainSoldQty) OVER (PARTITION BY w.ItemNo)
            / SUM(w.ChainWasThere) OVER (PARTITION BY w.ItemNo) AS ChainAverage
        FROM #Week AS w
        LEFT JOIN nav.[Item] AS i ON i.[No_] = w.ItemNo
    ),
    Season AS
    (
        SELECT
            ItemNo,
            WeekNo,
            SoldQty,
            COALESCE(
                CAST(SUM(ChainSoldQty) OVER (PARTITION BY CategoryCode, WeekNo) - ChainSoldQty AS float)
                / NULLIF(CAST(SUM(ChainAverage) OVER (PARTITION BY CategoryCode, WeekNo) - ChainAverage AS float), 0), 1
            ) AS Factor
        FROM ItemWeek
    ),
    Expected AS
    (
        SELECT
            s.ItemNo,
            s.SoldQty,
            COALESCE(
                s.Factor * SUM(s.SoldQty) OVER (PARTITION BY s.ItemNo)
                / NULLIF(SUM(s.Factor) OVER (PARTITION BY s.ItemNo), 0), AVG(s.SoldQty) OVER (PARTITION BY s.ItemNo)
            ) AS Quantity
        FROM Season AS s
        INNER JOIN #Week AS w ON w.ItemNo = s.ItemNo AND w.WeekNo = s.WeekNo
        WHERE w.WasThere = 1
    ),
    Steadiness AS
    (
        SELECT
            ItemNo,
            COUNT(*) AS Weeks,
            CAST(AVG(SoldQty) AS decimal(19, 1)) AS WeeklyQty,
            CAST(100 * SQRT(AVG(SQUARE(SoldQty - Quantity))) / NULLIF(AVG(SoldQty), 0) AS decimal(9, 1)) AS Variation
        FROM Expected
        GROUP BY ItemNo
    ),
    Goods AS
    (
        SELECT
            p.ItemNo,
            SUM(p.SoldQty) AS SoldQty,
            SUM(p.SalesAmount) AS SalesAmount,
            SUM(p.MarginAmount) AS MarginAmount,
            SUM(p.CostAmount) AS StockValue,
            IIF(@By = 'sales', SUM(p.SalesAmount), SUM(p.MarginAmount)) AS Amount
        FROM #Place AS p
        LEFT JOIN nav.[Item] AS i ON i.[No_] = p.ItemNo
        WHERE p.IsAsked = 1 AND (@ItemCategoryCode IS NULL OR i.[Item Category Code] = @ItemCategoryCode)
        GROUP BY p.ItemNo
        HAVING SUM(p.SoldQty) <> 0 OR SUM(p.Quantity) <> 0
    ),
    Ranked AS
    (
        SELECT
            ItemNo, SoldQty, SalesAmount, MarginAmount, StockValue, Amount,
            -- What loses money takes nothing away from the others.
            SUM(IIF(Amount > 0, Amount, 0)) OVER () AS Total,
            SUM(IIF(Amount > 0, Amount, 0)) OVER (ORDER BY Amount DESC, ItemNo ASC ROWS UNBOUNDED PRECEDING) AS UpToHere
        FROM Goods
    )
    SELECT
        r.ItemNo,
        i.[Description] AS ItemDescription,
        i.[Item Category Code] AS ItemCategoryCode,
        CASE
            WHEN r.SoldQty <= 0 THEN 'N'
            WHEN r.Amount <= 0 THEN 'C'
            WHEN r.UpToHere - r.Amount < 0.80 * r.Total THEN 'A'
            WHEN r.UpToHere - r.Amount < 0.95 * r.Total THEN 'B'
            ELSE 'C'
        END AS Abc,
        CASE
            WHEN r.SoldQty <= 0 OR s.Weeks < @FewestWeeks THEN ''
            WHEN s.Variation <= @XUpTo THEN 'X'
            WHEN s.Variation <= @YUpTo THEN 'Y'
            ELSE 'Z'
        END AS Xyz,
        r.SoldQty,
        r.SalesAmount,
        r.MarginAmount,
        CAST(100 * IIF(r.Amount > 0, r.Amount, 0) / NULLIF(r.Total, 0) AS decimal(9, 2)) AS SharePercent,
        CAST(100 * r.UpToHere / NULLIF(r.Total, 0) AS decimal(9, 2)) AS UpToHerePercent,
        s.WeeklyQty,
        s.Variation AS VariationPercent,
        COALESCE(s.Weeks, 0) AS Weeks,
        r.StockValue
    FROM Ranked AS r
    LEFT JOIN nav.[Item] AS i ON i.[No_] = r.ItemNo
    LEFT JOIN Steadiness AS s ON s.ItemNo = r.ItemNo
    ORDER BY r.Amount DESC, r.ItemNo ASC
    OPTION (RECOMPILE, MAXDOP 4);
END;
GO

-- The nine classes at a glance: how many items each has, what they bring in, and how much money lies in their stock.
CREATE OR ALTER PROCEDURE rpt.AbcXyzMatrix
    @ToDate            date,
    @Weeks             int = 26,
    @LocationCode      nvarchar(10) = NULL,
    @ItemCategoryCode  nvarchar(20) = NULL,
    @By                varchar(10) = 'sales',
    @XUpTo             decimal(5, 1) = 25,
    @YUpTo             decimal(5, 1) = 50
AS
BEGIN
    SET NOCOUNT ON;

    CREATE TABLE #Item
    (
        ItemNo            nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY,
        ItemDescription   nvarchar(100)   COLLATE DATABASE_DEFAULT NULL,
        ItemCategoryCode  nvarchar(20)    COLLATE DATABASE_DEFAULT NULL,
        Abc               char(1)         NOT NULL,
        Xyz               varchar(1)      NOT NULL,
        SoldQty           decimal(19, 5)  NOT NULL,
        SalesAmount       decimal(19, 2)  NOT NULL,
        MarginAmount      decimal(19, 2)  NOT NULL,
        SharePercent      decimal(9, 2)   NULL,
        UpToHerePercent   decimal(9, 2)   NULL,
        WeeklyQty         decimal(19, 1)  NULL,
        VariationPercent  decimal(9, 1)   NULL,
        Weeks             int             NOT NULL,
        StockValue        decimal(19, 2)  NOT NULL
    );
    INSERT INTO #Item
    (
        ItemNo, ItemDescription, ItemCategoryCode, Abc, Xyz, SoldQty, SalesAmount, MarginAmount, SharePercent,
        UpToHerePercent, WeeklyQty, VariationPercent, Weeks, StockValue
    )
    EXEC rpt.AbcXyz
        @ToDate = @ToDate, @Weeks = @Weeks, @LocationCode = @LocationCode, @ItemCategoryCode = @ItemCategoryCode,
        @By = @By, @XUpTo = @XUpTo, @YUpTo = @YUpTo;

    SELECT
        Abc,
        Xyz,
        COUNT(*) AS Items,
        SUM(SalesAmount) AS SalesAmount,
        CAST(100 * SUM(SalesAmount) / NULLIF(SUM(SUM(SalesAmount)) OVER (), 0) AS decimal(9, 1)) AS SalesPercent,
        SUM(MarginAmount) AS MarginAmount,
        SUM(StockValue) AS StockValue,
        CAST(100 * SUM(StockValue) / NULLIF(SUM(SUM(StockValue)) OVER (), 0) AS decimal(9, 1)) AS StockPercent
    FROM #Item
    GROUP BY Abc, Xyz
    ORDER BY Abc, Xyz;
END;
GO
