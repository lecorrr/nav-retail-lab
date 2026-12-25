-- Works out what each store needs from its warehouse, and shares the goods out when there are too few.
--
-- Need        Goods have to last until the delivery after this one: the days to the next proposal plus
--             the days that delivery takes, plus a margin. That many days of the store's average sales,
--             less what it has and what is on its way, rounded up to whole packs. What it has promised to a
--             web order does not count. Days without stock are left out of the average: an empty shelf says
--             nothing about demand.
-- Allocation  Pack by pack, each to the store that would otherwise run out first. The first pack that is
--             more than the warehouse has left ends the queue for its item. That is exact while the
--             stores share one pack size, and leaves a remainder behind if they do not.
--
-- The proposal only advises. Navision's own code creates the transfer orders from it, once a planner has released it
-- (R__16_repl_orders.sql). Run it for a day that is over: an entry posted while it works could be in one figure and
-- missing from another.
CREATE OR ALTER PROCEDURE repl.CreateProposal
    @AsOfDate      date,           -- counts everything posted up to the end of this day
    @HistoryDays   int = 56,
    @LeadTimeDays  int = 3,
    @ReviewDays    int = 7,
    @SafetyDays    int = 3,
    @ProposalId    int = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    IF @AsOfDate IS NULL
    BEGIN;
        THROW 51001, 'Give the day to calculate the proposal for.', 1;
    END;
    IF @HistoryDays IS NULL OR @HistoryDays NOT BETWEEN 7 AND 365
        OR @LeadTimeDays IS NULL OR @LeadTimeDays NOT BETWEEN 0 AND 60
        OR @ReviewDays IS NULL OR @ReviewDays NOT BETWEEN 1 AND 60
        OR @SafetyDays IS NULL OR @SafetyDays NOT BETWEEN 0 AND 60
    BEGIN;
        THROW 51002, 'Days out of range: history 7 to 365, lead time 0 to 60, review 1 to 60, safety 0 to 60.', 1;
    END;

    DECLARE @FirstDay date = DATEADD(DAY, 1 - @HistoryDays, @AsOfDate);
    DECLARE @NextDay date = DATEADD(DAY, 1, @AsOfDate);
    DECLARE @DaysToCover int = @LeadTimeDays + @ReviewDays + @SafetyDays;
    -- Two sales on the only day an item was in stock are no reason to order for two a day.
    DECLARE @FewestDays int = 7;
    DECLARE @LockResult int;

    CREATE TABLE #Sku
    (
        LocationCode  nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        ItemNo        nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        VariantCode   nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        SourceCode    nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        PackSize      decimal(19, 5)  NOT NULL,
        SafetyStock   decimal(19, 5)  NOT NULL,
        PRIMARY KEY (LocationCode, ItemNo, VariantCode)
    );
    CREATE TABLE #Stock
    (
        LocationCode  nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        ItemNo        nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        VariantCode   nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        Quantity      decimal(19, 5)  NOT NULL,
        PRIMARY KEY (LocationCode, ItemNo, VariantCode)
    );
    CREATE TABLE #Promised
    (
        LocationCode  nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        ItemNo        nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        VariantCode   nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        Quantity      decimal(19, 5)  NOT NULL,
        PRIMARY KEY (LocationCode, ItemNo, VariantCode)
    );
    CREATE TABLE #DayMovement
    (
        LocationCode  nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        ItemNo        nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        VariantCode   nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        PostingDate   date            NOT NULL,
        NetQty        decimal(19, 5)  NOT NULL,
        SoldQty       decimal(19, 5)  NOT NULL,
        PRIMARY KEY (LocationCode, ItemNo, VariantCode, PostingDate)
    );
    CREATE TABLE #Need
    (
        LocationCode  nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        ItemNo        nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        VariantCode   nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        SourceCode    nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        SoldQty       decimal(19, 5)  NOT NULL,
        DaysInStock   int             NOT NULL,
        DailyDemand   decimal(19, 5)  NOT NULL,
        OnHandQty     decimal(19, 5)  NOT NULL,
        PromisedQty   decimal(19, 5)  NOT NULL,
        IncomingQty   decimal(19, 5)  NOT NULL,
        TargetQty     decimal(19, 5)  NOT NULL,
        PackSize      decimal(19, 5)  NOT NULL,
        NeededPacks   int             NOT NULL,
        PRIMARY KEY (LocationCode, ItemNo, VariantCode)
    );

    BEGIN TRY
        BEGIN TRANSACTION;

        -- Two planners pressing the button together would each hand out the same goods.
        EXEC @LockResult = sys.sp_getapplock
            @Resource = N'repl.CreateProposal',
            @LockMode = 'Exclusive',
            @LockOwner = 'Transaction',
            @LockTimeout = 2000;
        IF @LockResult < 0
        BEGIN;
            THROW 51003, 'Another proposal is being calculated. Try again when it is done.', 1;
        END;

        INSERT INTO #Sku (LocationCode, ItemNo, VariantCode, SourceCode, PackSize, SafetyStock)
        SELECT
            k.[Location Code],
            k.[Item No_],
            k.[Variant Code],
            k.[Transfer-from Code],
            CASE WHEN k.[Order Multiple] > 0 THEN k.[Order Multiple] ELSE 1 END,
            k.[Safety Stock Quantity]
        FROM nav.[Stockkeeping Unit] AS k
        INNER JOIN nav.[Item] AS i ON i.[No_] = k.[Item No_]
        WHERE
            k.[Replenishment System] = 2  -- transfer
            AND k.[Transfer-from Code] <> N''
            AND i.[Blocked] = 0;

        INSERT INTO #Stock (LocationCode, ItemNo, VariantCode, Quantity)
        SELECT [Location Code], [Item No_], [Variant Code], SUM([Quantity])
        FROM nav.[Item Ledger Entry]
        WHERE [Posting Date] < @NextDay
        GROUP BY [Location Code], [Item No_], [Variant Code]
        OPTION (MAXDOP 4);

        INSERT INTO #Promised (LocationCode, ItemNo, VariantCode, Quantity)
        SELECT LocationCode, ItemNo, VariantCode, SUM(Quantity)
        FROM stock.Promised
        GROUP BY LocationCode, ItemNo, VariantCode;

        INSERT INTO #DayMovement (LocationCode, ItemNo, VariantCode, PostingDate, NetQty, SoldQty)
        SELECT
            k.LocationCode,
            k.ItemNo,
            k.VariantCode,
            CAST(e.[Posting Date] AS date),
            SUM(e.[Quantity]),
            -SUM(CASE WHEN e.[Entry Type] = 1 THEN e.[Quantity] ELSE 0 END)
        FROM nav.[Item Ledger Entry] AS e
        INNER JOIN #Sku AS k
            ON k.LocationCode = e.[Location Code] AND k.ItemNo = e.[Item No_] AND k.VariantCode = e.[Variant Code]
        WHERE e.[Posting Date] >= @FirstDay AND e.[Posting Date] < @NextDay
        GROUP BY k.LocationCode, k.ItemNo, k.VariantCode, CAST(e.[Posting Date] AS date)
        OPTION (MAXDOP 4);

        -- The closing stock of each day with movement, walked back from today's stock, says on how many
        -- days there was something to sell: the movement days themselves and the quiet days between them.
        WITH Closing AS
        (
            SELECT
                m.LocationCode,
                m.ItemNo,
                m.VariantCode,
                m.PostingDate,
                m.SoldQty,
                COALESCE(s.Quantity, 0) - SUM(m.NetQty) OVER (PARTITION BY m.LocationCode, m.ItemNo, m.VariantCode)
                    AS QtyBefore,
                SUM(m.NetQty) OVER
                (
                    PARTITION BY m.LocationCode, m.ItemNo, m.VariantCode
                    ORDER BY m.PostingDate ROWS UNBOUNDED PRECEDING
                ) AS QtyMoved,
                ROW_NUMBER() OVER (PARTITION BY m.LocationCode, m.ItemNo, m.VariantCode ORDER BY m.PostingDate)
                    AS DayNo,
                LEAD(m.PostingDate, 1, @NextDay) OVER
                    (PARTITION BY m.LocationCode, m.ItemNo, m.VariantCode ORDER BY m.PostingDate) AS NextMovement
            FROM #DayMovement AS m
            LEFT JOIN #Stock AS s
                ON s.LocationCode = m.LocationCode AND s.ItemNo = m.ItemNo AND s.VariantCode = m.VariantCode
        ),
        History AS
        (
            SELECT
                LocationCode,
                ItemNo,
                VariantCode,
                SUM(SoldQty) AS SoldQty,
                SUM(
                    CASE WHEN DayNo = 1 AND QtyBefore > 0 THEN DATEDIFF(DAY, @FirstDay, PostingDate) ELSE 0 END
                    + CASE WHEN QtyBefore + QtyMoved > 0 OR SoldQty > 0 THEN 1 ELSE 0 END
                    + CASE WHEN QtyBefore + QtyMoved > 0 THEN DATEDIFF(DAY, PostingDate, NextMovement) - 1 ELSE 0 END
                ) AS DaysInStock
            FROM Closing
            GROUP BY LocationCode, ItemNo, VariantCode
        ),
        -- Goods on their way: transfer orders, and released proposals whose orders do not exist yet.
        Incoming AS
        (
            SELECT LocationCode, ItemNo, VariantCode, SUM(Quantity) AS Quantity
            FROM
                (
                    SELECT
                        [Transfer-to Code] AS LocationCode,
                        [Item No_] AS ItemNo,
                        [Variant Code] AS VariantCode,
                        [Outstanding Qty_ (Base)] + [Qty_ in Transit (Base)] AS Quantity
                    FROM nav.[Transfer Line]
                    WHERE [Derived From Line No_] = 0
                    UNION ALL
                    SELECT l.LocationCode, l.ItemNo, l.VariantCode, l.AllocatedQty
                    FROM repl.ProposalLine AS l
                    INNER JOIN repl.Proposal AS p ON p.ProposalId = l.ProposalId AND p.Status = 'Released'
                ) AS o
            GROUP BY LocationCode, ItemNo, VariantCode
        )
        INSERT INTO #Need
        (
            LocationCode, ItemNo, VariantCode, SourceCode, SoldQty, DaysInStock, DailyDemand, OnHandQty, PromisedQty,
            IncomingQty, TargetQty, PackSize, NeededPacks
        )
        SELECT
            k.LocationCode,
            k.ItemNo,
            k.VariantCode,
            k.SourceCode,
            sold.Quantity,
            stocked.Days,
            demand.PerDay,
            onhand.Quantity,
            promised.Quantity,
            coming.Quantity,
            target.Quantity,
            k.PackSize,
            packs.Needed
        FROM #Sku AS k
        LEFT JOIN #Stock AS s
            ON s.LocationCode = k.LocationCode AND s.ItemNo = k.ItemNo AND s.VariantCode = k.VariantCode
        LEFT JOIN #Promised AS o
            ON o.LocationCode = k.LocationCode AND o.ItemNo = k.ItemNo AND o.VariantCode = k.VariantCode
        LEFT JOIN History AS h
            ON h.LocationCode = k.LocationCode AND h.ItemNo = k.ItemNo AND h.VariantCode = k.VariantCode
        LEFT JOIN Incoming AS t
            ON t.LocationCode = k.LocationCode AND t.ItemNo = k.ItemNo AND t.VariantCode = k.VariantCode
        CROSS APPLY (SELECT COALESCE(s.Quantity, 0) AS Quantity) AS onhand
        CROSS APPLY (SELECT COALESCE(o.Quantity, 0) AS Quantity) AS promised
        CROSS APPLY (SELECT CAST(COALESCE(t.Quantity, 0) AS decimal(19, 5)) AS Quantity) AS coming
        CROSS APPLY (SELECT CASE WHEN h.SoldQty > 0 THEN h.SoldQty ELSE 0 END AS Quantity) AS sold
        CROSS APPLY
            (
                SELECT COALESCE(h.DaysInStock, CASE WHEN onhand.Quantity > 0 THEN @HistoryDays ELSE 0 END) AS Days
            ) AS stocked
        CROSS APPLY (SELECT IIF(stocked.Days > @FewestDays, stocked.Days, @FewestDays) AS Days) AS sample
        CROSS APPLY
            (
                -- Multiplied before dividing. A rounded average times the days can land a hair above the
                -- stock on hand and order a whole pack for it.
                SELECT
                    CAST(sold.Quantity / sample.Days AS decimal(19, 5)) AS PerDay,
                    CAST(sold.Quantity * @DaysToCover / sample.Days AS decimal(19, 5)) AS Quantity
            ) AS demand
        CROSS APPLY
            (SELECT IIF(demand.Quantity > k.SafetyStock, demand.Quantity, k.SafetyStock) AS Quantity) AS target
        CROSS APPLY
            (
                SELECT
                    CAST(
                        CEILING(
                            (target.Quantity - onhand.Quantity + promised.Quantity - coming.Quantity) / k.PackSize
                        ) AS int
                    ) AS Needed
            ) AS packs
        WHERE packs.Needed > 0;

        IF EXISTS (SELECT 1 FROM #Need WHERE NeededPacks > (SELECT MAX(N) FROM util.Number))
        BEGIN;
            THROW 51004, 'A line needs more packs than util.Number has rows. Check its pack size.', 1;
        END;

        UPDATE repl.Proposal SET Status = 'Cancelled' WHERE AsOfDate = @AsOfDate AND Status = 'Draft';

        INSERT INTO repl.Proposal (AsOfDate, HistoryDays, LeadTimeDays, ReviewDays, SafetyDays)
        VALUES (@AsOfDate, @HistoryDays, @LeadTimeDays, @ReviewDays, @SafetyDays);
        SET @ProposalId = SCOPE_IDENTITY();

        -- What the warehouse can give: its stock less what it has promised already, to transfer orders, to released
        -- proposals and to web orders, and less the safety stock it keeps for itself.
        WITH Available AS
        (
            SELECT
                s.LocationCode AS SourceCode,
                s.ItemNo,
                s.VariantCode,
                s.Quantity - COALESCE(o.Quantity, 0) - COALESCE(k.[Safety Stock Quantity], 0) AS Quantity
            FROM #Stock AS s
            LEFT JOIN #Promised AS o
                ON o.LocationCode = s.LocationCode AND o.ItemNo = s.ItemNo AND o.VariantCode = s.VariantCode
            LEFT JOIN nav.[Stockkeeping Unit] AS k
                ON k.[Location Code] = s.LocationCode AND k.[Item No_] = s.ItemNo AND k.[Variant Code] = s.VariantCode
        ),
        Pack AS
        (
            -- Days the store can sell before this pack is the one it is missing.
            SELECT
                n.SourceCode,
                n.LocationCode,
                n.ItemNo,
                n.VariantCode,
                n.PackSize,
                n.DailyDemand,
                p.N AS PackNo,
                (n.OnHandQty - n.PromisedQty + n.IncomingQty + (p.N - 1) * n.PackSize) / NULLIF(n.DailyDemand, 0)
                    AS DaysCovered
            FROM #Need AS n
            INNER JOIN util.Number AS p ON p.N <= n.NeededPacks
        ),
        Queue AS
        (
            SELECT
                SourceCode,
                LocationCode,
                ItemNo,
                VariantCode,
                PackSize,
                SUM(PackSize) OVER
                (
                    PARTITION BY SourceCode, ItemNo, VariantCode
                    ORDER BY COALESCE(DaysCovered, 99999) ASC, DailyDemand DESC, LocationCode ASC, PackNo ASC
                    ROWS UNBOUNDED PRECEDING
                ) AS TakenQty
            FROM Pack
        ),
        Allocated AS
        (
            SELECT q.LocationCode, q.ItemNo, q.VariantCode, SUM(q.PackSize) AS Quantity
            FROM Queue AS q
            INNER JOIN Available AS a
                ON a.SourceCode = q.SourceCode AND a.ItemNo = q.ItemNo AND a.VariantCode = q.VariantCode
            WHERE q.TakenQty <= a.Quantity
            GROUP BY q.LocationCode, q.ItemNo, q.VariantCode
        )
        INSERT INTO repl.ProposalLine
        (
            ProposalId, LocationCode, ItemNo, VariantCode, SourceCode, SoldQty, DaysInStock, DailyDemand, OnHandQty,
            PromisedQty, IncomingQty, TargetQty, PackSize, NeededQty, AllocatedQty
        )
        SELECT
            @ProposalId,
            n.LocationCode,
            n.ItemNo,
            n.VariantCode,
            n.SourceCode,
            n.SoldQty,
            n.DaysInStock,
            n.DailyDemand,
            n.OnHandQty,
            n.PromisedQty,
            n.IncomingQty,
            n.TargetQty,
            n.PackSize,
            n.NeededPacks * n.PackSize,
            COALESCE(a.Quantity, 0)
        FROM #Need AS n
        LEFT JOIN Allocated AS a
            ON a.LocationCode = n.LocationCode AND a.ItemNo = n.ItemNo AND a.VariantCode = n.VariantCode;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        THROW;
    END CATCH;

    SELECT
        @ProposalId AS ProposalId,
        COUNT(*) AS Lines,
        COUNT(DISTINCT LocationCode) AS Stores,
        COALESCE(SUM(NeededQty), 0) AS NeededQty,
        COALESCE(SUM(AllocatedQty), 0) AS AllocatedQty,
        COALESCE(SUM(CASE WHEN AllocatedQty < NeededQty THEN 1 ELSE 0 END), 0) AS LinesCutShort
    FROM repl.ProposalLine
    WHERE ProposalId = @ProposalId;
END;
GO
