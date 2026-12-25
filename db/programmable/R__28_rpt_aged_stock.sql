-- How long the goods in stock have been in the company.

-- What belongs together when goods are used up first in, first out. In a store or a warehouse that is all there is of
-- an item. On the road it is one line of a transfer order: a van that overtakes another does not change its load.
CREATE OR ALTER FUNCTION rpt.BatchOf
(
    @IsInTransit  tinyint,  -- of the location
    @OrderNo      nvarchar(20),
    @OrderLineNo  int
)
RETURNS TABLE
AS
RETURN
(
    SELECT IIF(@IsInTransit = 1, CONCAT(@OrderNo, N'/', @OrderLineNo), N'') AS Batch
);
GO

-- The goods in stock at the end of a day by the day they came to the company. Navision's own report on the age of the
-- stock starts again with every transfer. This one goes back from the store to the road, to the warehouse and to the
-- purchase. For that it numbers the pieces that came to a place and those that left it. Number seven to leave is number
-- seven that came.
--
-- It relies on ledgers that are in order, as ops.CheckLedgers wants them.
CREATE OR ALTER PROCEDURE rpt.StockByArrival
    @OnDate  date
AS
BEGIN
    SET NOCOUNT ON;

    IF @OnDate IS NULL
    BEGIN;
        THROW 52001, 'Give the day to report on.', 1;
    END;

    DECLARE @NextDay date = DATEADD(DAY, 1, @OnDate), @Hop int = 0;

    CREATE TABLE #Stock
    (
        ItemNo        nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        LocationCode  nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        VariantCode   nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        Batch         nvarchar(40)    COLLATE DATABASE_DEFAULT NOT NULL,
        Quantity      decimal(19, 5)  NOT NULL,
        PRIMARY KEY (ItemNo, LocationCode, VariantCode, Batch)
    );
    INSERT INTO #Stock (ItemNo, LocationCode, VariantCode, Batch, Quantity)
    SELECT t.[Item No_], t.[Location Code], t.[Variant Code], N'', SUM(t.[Quantity])
    FROM nav.[Value Entry Totals] AS t
    LEFT JOIN nav.[Location] AS l ON l.[Code] = t.[Location Code]
    WHERE t.[Posting Date] < @NextDay AND COALESCE(l.[Use As In-Transit], 0) = 0
    GROUP BY t.[Item No_], t.[Location Code], t.[Variant Code]
    HAVING SUM(t.[Quantity]) > 0
    UNION ALL
    SELECT e.[Item No_], e.[Location Code], e.[Variant Code], MAX(b.Batch), SUM(e.[Quantity])
    FROM nav.[Item Ledger Entry] AS e
    INNER JOIN nav.[Location] AS l ON l.[Code] = e.[Location Code]
    CROSS APPLY rpt.BatchOf(l.[Use As In-Transit], e.[Order No_], e.[Order Line No_]) AS b
    WHERE e.[Posting Date] < @NextDay AND l.[Use As In-Transit] = 1
    GROUP BY e.[Item No_], e.[Location Code], e.[Variant Code], e.[Order No_], e.[Order Line No_]
    HAVING SUM(e.[Quantity]) > 0
    OPTION (RECOMPILE, MAXDOP 4);

    -- The goods in stock, as pieces of the entry that brought them. Each round follows those that came with a transfer
    -- to the entry that had brought them to the place before.
    CREATE TABLE #Goods
    (
        Hop             int             NOT NULL,
        ItemNo          nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        LocationCode    nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        VariantCode     nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        HereSince       date            NOT NULL,
        ArrivedOn       date            NOT NULL,
        DocumentNo      nvarchar(20)    COLLATE DATABASE_DEFAULT NULL,  -- of the transfer that brought them
        DocumentLineNo  int             NULL,
        FirstPiece      decimal(19, 5)  NOT NULL,  -- the pieces after this one
        LastPiece       decimal(19, 5)  NOT NULL   -- up to and including this one
    );
    -- What is there now came last.
    WITH Receipt AS
    (
        SELECT
            e.[Item No_], e.[Location Code], e.[Variant Code], e.[Posting Date], e.[Entry Type], e.[Document No_],
            e.[Document Line No_], e.[Quantity], s.Quantity AS InStock,
            SUM(e.[Quantity]) OVER
            (
                PARTITION BY e.[Item No_], e.[Location Code], e.[Variant Code], b.Batch
                ORDER BY e.[Posting Date] DESC, e.[Entry No_] DESC ROWS UNBOUNDED PRECEDING
            ) AS CameSince
        FROM nav.[Item Ledger Entry] AS e
        LEFT JOIN nav.[Location] AS l ON l.[Code] = e.[Location Code]
        CROSS APPLY rpt.BatchOf(l.[Use As In-Transit], e.[Order No_], e.[Order Line No_]) AS b
        INNER JOIN #Stock AS s
            ON s.ItemNo = e.[Item No_] AND s.LocationCode = e.[Location Code] AND s.VariantCode = e.[Variant Code]
            AND s.Batch = b.Batch
        WHERE e.[Positive] = 1 AND e.[Posting Date] < @NextDay
    )
    INSERT INTO #Goods
    (
        Hop, ItemNo, LocationCode, VariantCode, HereSince, ArrivedOn, DocumentNo, DocumentLineNo, FirstPiece, LastPiece
    )
    SELECT
        @Hop, [Item No_], [Location Code], [Variant Code], [Posting Date], [Posting Date],
        IIF([Entry Type] = 4, [Document No_], NULL), IIF([Entry Type] = 4, [Document Line No_], NULL),
        IIF(CameSince > InStock, CameSince - InStock, 0), [Quantity]
    FROM Receipt
    WHERE CameSince - [Quantity] < InStock
    OPTION (RECOMPILE, MAXDOP 4);

    -- The other entry of each transfer, which took the goods out of the place before.
    CREATE TABLE #Issue
    (
        Hop             int             NOT NULL,
        DocumentNo      nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        DocumentLineNo  int             NOT NULL,
        EntryNo         int             NOT NULL,
        ItemNo          nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        LocationCode    nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        VariantCode     nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        Batch           nvarchar(40)    COLLATE DATABASE_DEFAULT NOT NULL,
        INDEX ByHop CLUSTERED (Hop, DocumentNo, DocumentLineNo)
    );
    -- Everything that ever came to these places or left them, with the numbers of its pieces.
    CREATE TABLE #Entry
    (
        EntryNo         int             NOT NULL,
        IsReceipt       bit             NOT NULL,
        ItemNo          nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        LocationCode    nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        VariantCode     nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        Batch           nvarchar(40)    COLLATE DATABASE_DEFAULT NOT NULL,
        PostingDate     date            NOT NULL,
        DocumentNo      nvarchar(20)    COLLATE DATABASE_DEFAULT NULL,
        DocumentLineNo  int             NULL,
        Quantity        decimal(19, 5)  NOT NULL,
        LastPiece       decimal(19, 5)  NOT NULL,
        INDEX ByPiece CLUSTERED (ItemNo, LocationCode, VariantCode, Batch, IsReceipt, LastPiece),
        INDEX ByEntry NONCLUSTERED (EntryNo)
    );

    WHILE EXISTS (SELECT 1 FROM #Goods WHERE Hop = @Hop AND DocumentNo IS NOT NULL)
    BEGIN
        INSERT INTO #Issue (Hop, DocumentNo, DocumentLineNo, EntryNo, ItemNo, LocationCode, VariantCode, Batch)
        SELECT
            @Hop, e.[Document No_], e.[Document Line No_], e.[Entry No_], e.[Item No_], e.[Location Code],
            e.[Variant Code], b.Batch
        FROM
            (
                SELECT DISTINCT DocumentNo, DocumentLineNo, ItemNo, VariantCode
                FROM #Goods
                WHERE Hop = @Hop AND DocumentNo IS NOT NULL
            ) AS g
        INNER JOIN nav.[Item Ledger Entry] AS e
            ON e.[Document No_] = g.DocumentNo AND e.[Document Line No_] = g.DocumentLineNo
            AND e.[Item No_] = g.ItemNo AND e.[Variant Code] = g.VariantCode
        LEFT JOIN nav.[Location] AS l ON l.[Code] = e.[Location Code]
        CROSS APPLY rpt.BatchOf(l.[Use As In-Transit], e.[Order No_], e.[Order Line No_]) AS b
        WHERE e.[Entry Type] = 4 AND e.[Positive] = 0
        OPTION (RECOMPILE);

        -- Two questions in one: the road is searched by order, the other places by item.
        WITH Wanted AS
        (
            SELECT ItemNo, LocationCode, VariantCode, Batch
            FROM #Issue
            GROUP BY ItemNo, LocationCode, VariantCode, Batch
            HAVING MIN(Hop) = @Hop
        ),
        Movement AS
        (
            SELECT
                e.[Entry No_], e.[Positive], e.[Item No_], e.[Location Code], e.[Variant Code], w.Batch,
                e.[Posting Date], e.[Entry Type], e.[Document No_], e.[Document Line No_], e.[Quantity]
            FROM nav.[Item Ledger Entry] AS e
            INNER JOIN Wanted AS w
                ON w.ItemNo = e.[Item No_] AND w.LocationCode = e.[Location Code] AND w.VariantCode = e.[Variant Code]
            WHERE w.Batch = N'' AND e.[Posting Date] < @NextDay
            UNION ALL
            SELECT
                e.[Entry No_], e.[Positive], e.[Item No_], e.[Location Code], e.[Variant Code], w.Batch,
                e.[Posting Date], e.[Entry Type], e.[Document No_], e.[Document Line No_], e.[Quantity]
            FROM nav.[Item Ledger Entry] AS e
            INNER JOIN Wanted AS w
                ON w.Batch = CONCAT(e.[Order No_], N'/', e.[Order Line No_]) AND w.LocationCode = e.[Location Code]
                AND w.ItemNo = e.[Item No_] AND w.VariantCode = e.[Variant Code]
            WHERE w.Batch <> N'' AND e.[Posting Date] < @NextDay
        )
        INSERT INTO #Entry
        (
            EntryNo, IsReceipt, ItemNo, LocationCode, VariantCode, Batch, PostingDate, DocumentNo, DocumentLineNo,
            Quantity, LastPiece
        )
        SELECT
            [Entry No_], [Positive], [Item No_], [Location Code], [Variant Code], Batch, [Posting Date],
            IIF([Entry Type] = 4, [Document No_], NULL), IIF([Entry Type] = 4, [Document Line No_], NULL),
            ABS([Quantity]),
            SUM(ABS([Quantity])) OVER
            (
                PARTITION BY [Item No_], [Location Code], [Variant Code], Batch, [Positive]
                ORDER BY [Posting Date], [Entry No_] ROWS UNBOUNDED PRECEDING
            )
        FROM Movement
        OPTION (RECOMPILE, MAXDOP 4);

        INSERT INTO #Goods
        (
            Hop, ItemNo, LocationCode, VariantCode, HereSince, ArrivedOn, DocumentNo, DocumentLineNo, FirstPiece,
            LastPiece
        )
        SELECT
            @Hop + 1, g.ItemNo, g.LocationCode, g.VariantCode, g.HereSince, r.PostingDate, r.DocumentNo,
            r.DocumentLineNo,
            IIF(p.FirstPiece > r.LastPiece - r.Quantity, p.FirstPiece - r.LastPiece + r.Quantity, 0),
            IIF(p.LastPiece < r.LastPiece, p.LastPiece - r.LastPiece + r.Quantity, r.Quantity)
        FROM #Goods AS g
        INNER JOIN #Issue AS i
            ON i.Hop = g.Hop AND i.DocumentNo = g.DocumentNo AND i.DocumentLineNo = g.DocumentLineNo
            AND i.ItemNo = g.ItemNo AND i.VariantCode = g.VariantCode
        INNER JOIN #Entry AS e ON e.EntryNo = i.EntryNo
        CROSS APPLY
            (
                SELECT
                    e.LastPiece - e.Quantity + g.FirstPiece AS FirstPiece,
                    e.LastPiece - e.Quantity + g.LastPiece AS LastPiece
            ) AS p
        INNER JOIN #Entry AS r
            ON r.ItemNo = e.ItemNo AND r.LocationCode = e.LocationCode AND r.VariantCode = e.VariantCode
            AND r.Batch = e.Batch AND r.IsReceipt = 1
            AND r.LastPiece > p.FirstPiece AND r.LastPiece - r.Quantity < p.LastPiece
        WHERE g.Hop = @Hop
        OPTION (RECOMPILE);

        SET @Hop += 1;
    END;

    -- Costs are shared out as differences between rounded running totals, so that they add up to the kopeck.
    WITH Arrival AS
    (
        SELECT ItemNo, LocationCode, VariantCode, ArrivedOn, HereSince, SUM(LastPiece - FirstPiece) AS Quantity
        FROM #Goods
        WHERE DocumentNo IS NULL
        GROUP BY ItemNo, LocationCode, VariantCode, ArrivedOn, HereSince
    ),
    Running AS
    (
        SELECT
            ItemNo, LocationCode, VariantCode, ArrivedOn, HereSince, Quantity,
            SUM(Quantity) OVER
            (
                PARTITION BY ItemNo, LocationCode, VariantCode ORDER BY ArrivedOn, HereSince ROWS UNBOUNDED PRECEDING
            ) AS UpToHere,
            SUM(Quantity) OVER (PARTITION BY ItemNo, LocationCode, VariantCode) AS Total
        FROM Arrival
    ),
    Cost AS
    (
        SELECT
            [Item No_] AS ItemNo,
            [Location Code] AS LocationCode,
            [Variant Code] AS VariantCode,
            CAST(SUM([Cost Amount]) AS decimal(19, 2)) AS Amount
        FROM nav.[Value Entry Totals]
        WHERE [Posting Date] < @NextDay
        GROUP BY [Item No_], [Location Code], [Variant Code]
    )
    SELECT
        r.LocationCode, r.ItemNo, r.VariantCode, r.ArrivedOn, r.HereSince,
        CAST(r.Quantity AS decimal(19, 5)) AS Quantity,
        CAST(
            ROUND(c.Amount * r.UpToHere / r.Total, 2) - ROUND(c.Amount * (r.UpToHere - r.Quantity) / r.Total, 2)
            AS decimal(19, 2)
        ) AS CostAmount
    FROM Running AS r
    INNER JOIN Cost AS c
        ON c.ItemNo = r.ItemNo AND c.LocationCode = r.LocationCode AND c.VariantCode = r.VariantCode
    ORDER BY r.LocationCode, r.ItemNo, r.VariantCode, r.ArrivedOn, r.HereSince
    OPTION (RECOMPILE, MAXDOP 4);
END;
GO

-- The stock by how long the goods have been in the company: first of each category, then of each store.
CREATE OR ALTER PROCEDURE rpt.AgedStock
    @OnDate  date
AS
BEGIN
    SET NOCOUNT ON;

    CREATE TABLE #Arrival
    (
        LocationCode  nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        ItemNo        nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        VariantCode   nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        ArrivedOn     date            NOT NULL,
        HereSince     date            NOT NULL,
        Quantity      decimal(19, 5)  NOT NULL,
        CostAmount    decimal(19, 2)  NOT NULL
    );
    INSERT INTO #Arrival (LocationCode, ItemNo, VariantCode, ArrivedOn, HereSince, Quantity, CostAmount)
    EXEC rpt.StockByArrival @OnDate = @OnDate;

    SELECT
        g.GroupedBy,
        IIF(g.GroupedBy = 'category', i.[Item Category Code], a.LocationCode) AS Code,
        IIF(g.GroupedBy = 'category', c.[Description], l.[Name]) AS Name,
        SUM(a.Quantity) AS Quantity,
        SUM(a.CostAmount) AS CostAmount,
        SUM(IIF(d.Days <= 30, a.CostAmount, 0)) AS UpTo30Days,
        SUM(IIF(d.Days BETWEEN 31 AND 90, a.CostAmount, 0)) AS UpTo90Days,
        SUM(IIF(d.Days BETWEEN 91 AND 180, a.CostAmount, 0)) AS UpTo180Days,
        SUM(IIF(d.Days BETWEEN 181 AND 365, a.CostAmount, 0)) AS UpTo365Days,
        SUM(IIF(d.Days > 365, a.CostAmount, 0)) AS Older,
        CAST(SUM(a.CostAmount * d.Days) / NULLIF(SUM(a.CostAmount), 0) AS decimal(9, 1)) AS AverageDays
    FROM #Arrival AS a
    LEFT JOIN nav.[Item] AS i ON i.[No_] = a.ItemNo
    LEFT JOIN nav.[Item Category] AS c ON c.[Code] = i.[Item Category Code]
    LEFT JOIN nav.[Location] AS l ON l.[Code] = a.LocationCode
    CROSS APPLY (SELECT DATEDIFF(DAY, a.ArrivedOn, @OnDate) AS Days) AS d
    CROSS JOIN (VALUES ('category'), ('store')) AS g (GroupedBy)
    GROUP BY
        g.GroupedBy,
        IIF(g.GroupedBy = 'category', i.[Item Category Code], a.LocationCode),
        IIF(g.GroupedBy = 'category', c.[Description], l.[Name])
    ORDER BY g.GroupedBy, Code;
END;
GO

-- The goods that have been in the company for more than so many days, those with the most money in them first. It says
-- since when they are where they are, when one was last sold there, and which other store sells them best.
CREATE OR ALTER PROCEDURE rpt.OldestStock
    @OnDate        date,
    @OlderThan     int = 180,
    @LocationCode  nvarchar(10) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    CREATE TABLE #Arrival
    (
        LocationCode  nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        ItemNo        nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        VariantCode   nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        ArrivedOn     date            NOT NULL,
        HereSince     date            NOT NULL,
        Quantity      decimal(19, 5)  NOT NULL,
        CostAmount    decimal(19, 2)  NOT NULL
    );
    INSERT INTO #Arrival (LocationCode, ItemNo, VariantCode, ArrivedOn, HereSince, Quantity, CostAmount)
    EXEC rpt.StockByArrival @OnDate = @OnDate;

    WITH Old AS
    (
        SELECT
            LocationCode, ItemNo, MIN(ArrivedOn) AS ArrivedOn, MIN(HereSince) AS HereSince, SUM(Quantity) AS Quantity,
            SUM(CostAmount) AS CostAmount
        FROM #Arrival
        WHERE
            DATEDIFF(DAY, ArrivedOn, @OnDate) > @OlderThan
            AND (@LocationCode IS NULL OR LocationCode = @LocationCode)
        GROUP BY LocationCode, ItemNo
    ),
    Sold AS
    (
        SELECT
            t.[Item No_] AS ItemNo,
            t.[Location Code] AS LocationCode,
            MAX(t.[Posting Date]) AS LastSold,
            -SUM(IIF(t.[Posting Date] > DATEADD(DAY, -90, @OnDate), t.[Quantity], 0)) AS SoldIn90Days
        FROM nav.[Value Entry Totals] AS t
        WHERE
            t.[Item Ledger Entry Type] = 1
            AND t.[Posting Date] < DATEADD(DAY, 1, @OnDate)
            AND t.[Item No_] IN (SELECT ItemNo FROM Old)
        GROUP BY t.[Item No_], t.[Location Code]
    )
    SELECT
        o.LocationCode,
        o.ItemNo,
        i.[Description] AS ItemDescription,
        o.Quantity,
        o.CostAmount,
        DATEDIFF(DAY, o.ArrivedOn, @OnDate) AS Days,
        o.ArrivedOn,
        o.HereSince,
        CAST(s.LastSold AS date) AS LastSold,
        CAST(COALESCE(s.SoldIn90Days, 0) AS decimal(19, 5)) AS SoldIn90Days,
        COALESCE(b.LocationCode, N'') AS BestStore,
        CAST(COALESCE(b.SoldIn90Days, 0) AS decimal(19, 5)) AS SoldThere
    FROM Old AS o
    LEFT JOIN nav.[Item] AS i ON i.[No_] = o.ItemNo
    LEFT JOIN Sold AS s ON s.ItemNo = o.ItemNo AND s.LocationCode = o.LocationCode
    OUTER APPLY
        (
            SELECT TOP (1) x.LocationCode, x.SoldIn90Days
            FROM Sold AS x
            WHERE x.ItemNo = o.ItemNo AND x.LocationCode <> o.LocationCode AND x.SoldIn90Days > 0
            ORDER BY x.SoldIn90Days DESC, x.LocationCode ASC
        ) AS b
    ORDER BY o.CostAmount DESC, o.LocationCode ASC, o.ItemNo ASC
    OPTION (RECOMPILE, MAXDOP 4);
END;
GO
