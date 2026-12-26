-- The tills of the simulated chain. The ledger has what every store sold on a day, and here it becomes receipts: who
-- bought what together, when, and how he paid.
--
-- A few things go wrong, and always the same ones, by days of the period:
--
--    6th    the first store sells something that Navision does not take, because by its books there is none
--   12th    the documents of a till in the third store stay there, because the connection is down
--   15th    or the Monday after it: the tills of the second store still have the prices of the week before
--   18th    one receipt of the second store stays there
CREATE OR ALTER PROCEDURE sim.CreateReceipts
    @FirstDay  date,
    @LastDay   date
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @Seed int, @FirstMonday date, @LastDate date;
    DECLARE @FirstDone date, @LastDone date;

    SELECT @Seed = Seed, @FirstMonday = FirstMonday, @LastDate = LastDate
    FROM sim.LoadedCompany
    WHERE FinishedAt IS NOT NULL;
    SELECT @FirstDone = MIN(Day), @LastDone = MAX(Day) FROM sim.TillPackage;

    -- The last month of the company's trade is not over.
    IF @LastDay > @LastDate
    BEGIN
        SET @LastDay = @LastDate;
    END;
    IF @Seed IS NULL OR @FirstDay IS NULL OR @LastDay IS NULL OR @FirstDay > @LastDay OR @FirstDay < @FirstMonday
    BEGIN;
        THROW 53007, 'Load a company, and give a period of its trade.', 1;
    END;
    IF @FirstDay >= @FirstDone AND @LastDay <= @LastDone
    BEGIN
        RETURN;
    END;
    IF @FirstDay <= @LastDone
    BEGIN;
        THROW 53008, 'A till numbers its receipts as time goes by. Give a period after the last one.', 1;
    END;

    BEGIN TRANSACTION;

    DECLARE @OldPricesDay date = DATEADD(DAY, 14 + (7 - DATEDIFF(DAY, '19000101', @FirstDay) % 7) % 7, @FirstDay);

    -- One till, or two or three in the stores that sell the most. They have been in use for a while.
    INSERT INTO till.Register (RegisterNo, LocationCode, DeskNo, OpenedOn, LastNoBefore)
    SELECT
        4000000000 + 10 * s.StoreNo + n.N,
        l.[Code],
        n.N,
        @FirstDay,
        5000 + 317 * s.StoreNo + 41 * n.N
    FROM sim.Store AS s
    INNER JOIN nav.[Location] AS l ON l.[Code] = CONCAT(N'S', RIGHT(CONCAT(N'00', s.StoreNo), 3))
    INNER JOIN util.Number AS n ON n.N <= 1 + IIF(s.Weight >= 1, 1, 0) + IIF(s.Weight >= 1.5, 1, 0)
    WHERE NOT EXISTS (SELECT 1 FROM till.Register AS g WHERE g.LocationCode = l.[Code]);

    INSERT INTO bas.Exchange (BeginsOn)
    SELECT @FirstDay
    WHERE NOT EXISTS (SELECT 1 FROM bas.Exchange);

    CREATE TABLE #Sold
    (
        LocationCode  nvarchar(10)   COLLATE DATABASE_DEFAULT NOT NULL,
        Day           date           NOT NULL,
        ItemNo        nvarchar(20)   COLLATE DATABASE_DEFAULT NOT NULL,
        Pieces        int            NOT NULL,
        UnitPrice     decimal(9, 2)  NOT NULL,  -- with VAT, before the discount
        Discount      decimal(3, 2)  NOT NULL,
        PRIMARY KEY (LocationCode, Day, ItemNo)
    );
    CREATE TABLE #Visit
    (
        VisitId         int            IDENTITY (1, 1) NOT NULL PRIMARY KEY,
        LocationCode    nvarchar(10)   COLLATE DATABASE_DEFAULT NOT NULL,
        Day             date           NOT NULL,
        BasketNo        int            NOT NULL,
        RegisterNo      bigint         NOT NULL,
        PaidAt          datetime2(0)   NOT NULL,
        PaysByCard      bit            NOT NULL,
        IsRungUpTwice   bit            NOT NULL,
        ReturnedItemNo  nvarchar(20)   COLLATE DATABASE_DEFAULT NULL  -- one piece of it comes back an hour later
    );
    CREATE TABLE #Document
    (
        RegisterNo  bigint        NOT NULL,
        DocumentNo  int           NOT NULL,
        Day         date          NOT NULL,
        IssuedAt    datetime2(0)  NOT NULL,
        Kind        varchar(10)   COLLATE DATABASE_DEFAULT NOT NULL,
        VisitId     int           NULL,
        IsLate      bit           NOT NULL DEFAULT (0),
        PRIMARY KEY (RegisterNo, DocumentNo)
    );
    CREATE TABLE #Line
    (
        RegisterNo  bigint          NOT NULL,
        DocumentNo  int             NOT NULL,
        Position    int             NOT NULL,
        ItemNo      nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        Pieces      int             NOT NULL,
        UnitPrice   decimal(9, 2)   NOT NULL,
        FullAmount  decimal(19, 2)  NOT NULL,  -- before the discount
        Amount      decimal(19, 2)  NOT NULL,
        PRIMARY KEY (RegisterNo, DocumentNo, Position)
    );
    CREATE TABLE #Total
    (
        RegisterNo  bigint          NOT NULL,
        DocumentNo  int             NOT NULL,
        Day         date            NOT NULL,
        IsReturn    bit             NOT NULL,
        PaysByCard  bit             NOT NULL,
        FullAmount  decimal(19, 2)  NOT NULL,
        Amount      decimal(19, 2)  NOT NULL,
        Paid        decimal(19, 2)  NOT NULL,  -- in cash there is nothing smaller than 50 kopecks
        Vat         decimal(19, 2)  NOT NULL,
        PRIMARY KEY (RegisterNo, DocumentNo)
    );
    INSERT INTO #Sold (LocationCode, Day, ItemNo, Pieces, UnitPrice, Discount)
    SELECT v.[Location Code], d.Day, v.[Item No_], -SUM(v.[Quantity]), w.UnitPrice, MAX(p.Discount)
    FROM nav.[Value Entry Totals] AS v
    INNER JOIN sim.WarehouseItem AS w ON w.ItemNo = v.[Item No_]
    CROSS APPLY (SELECT CAST(v.[Posting Date] AS date) AS Day) AS d
    CROSS APPLY
        sim.Promotion
        (
            @Seed,
            DATEDIFF(DAY, @FirstMonday, d.Day) / 7 - IIF(v.[Location Code] = N'S002' AND d.Day = @OldPricesDay, 1, 0),
            v.[Item No_]
        ) AS p
    WHERE
        v.[Item Ledger Entry Type] = 1
        AND v.[Posting Date] >= @FirstDay
        AND v.[Posting Date] < DATEADD(DAY, 1, @LastDay)
    GROUP BY v.[Location Code], d.Day, v.[Item No_], w.UnitPrice
    HAVING SUM(v.[Quantity]) < 0;

    INSERT INTO #Sold (LocationCode, Day, ItemNo, Pieces, UnitPrice, Discount)
    SELECT TOP (1) N'S001', DATEADD(DAY, 5, @FirstDay), w.ItemNo, 2, w.UnitPrice, 0
    FROM sim.WarehouseItem AS w
    WHERE
        DATEADD(DAY, 5, @FirstDay) <= @LastDay
        AND NOT EXISTS (SELECT 1 FROM sim.StoreItem AS i WHERE i.LocationCode = N'S001' AND i.ItemNo = w.ItemNo)
    ORDER BY w.ItemNo;

    -- Every piece goes into a basket, three into one on average, and every basket to a till at some time of the day.
    SELECT b.LocationCode, b.Day, b.BasketNo, b.ItemNo, b.UnitPrice, b.Discount, COUNT(*) AS Pieces
    INTO #Basket
    FROM
        (
            SELECT
                s.LocationCode, s.Day, s.ItemNo, s.UnitPrice, s.Discount,
                1 + CAST(FLOOR(u.U * CEILING(s.OfDay / 3.0)) AS int) AS BasketNo
            FROM
                (
                    SELECT
                        LocationCode, Day, ItemNo, Pieces, UnitPrice, Discount,
                        SUM(Pieces) OVER (PARTITION BY LocationCode, Day) AS OfDay
                    FROM #Sold
                ) AS s
            INNER JOIN util.Number AS n ON n.N <= s.Pieces
            CROSS APPLY
                sim.Uniform(@Seed, 'basket', CONCAT(s.LocationCode, N'|', s.Day, N'|', s.ItemNo, N'|', n.N)) AS u
        ) AS b
    GROUP BY b.LocationCode, b.Day, b.BasketNo, b.ItemNo, b.UnitPrice, b.Discount;

    INSERT INTO #Visit
        (LocationCode, Day, BasketNo, RegisterNo, PaidAt, PaysByCard, IsRungUpTwice, ReturnedItemNo)
    SELECT
        b.LocationCode,
        b.Day,
        b.BasketNo,
        g.RegisterNo,
        DATEADD(SECOND, CAST(FLOOR(t.U * 43200) AS int), DATEADD(HOUR, 9, CAST(b.Day AS datetime2(0)))),
        IIF(c.U < 0.62, 1, 0),
        IIF(m.U < 0.005, 1, 0),
        IIF(m.U > 0.985 AND t.U < 0.75, b.FirstItemNo, NULL)
    FROM
        (
            SELECT LocationCode, Day, BasketNo, MIN(ItemNo) AS FirstItemNo
            FROM #Basket
            GROUP BY LocationCode, Day, BasketNo
        ) AS b
    CROSS APPLY (SELECT CONCAT(b.LocationCode, N'|', b.Day, N'|', b.BasketNo) AS VisitKey) AS k
    CROSS APPLY sim.Uniform(@Seed, 'till', k.VisitKey) AS r
    CROSS APPLY sim.Uniform(@Seed, 'time', k.VisitKey) AS t
    CROSS APPLY sim.Uniform(@Seed, 'card', k.VisitKey) AS c
    CROSS APPLY sim.Uniform(@Seed, 'mistake', k.VisitKey) AS m
    CROSS APPLY (SELECT COUNT(*) AS Tills FROM till.Register WHERE LocationCode = b.LocationCode) AS n
    INNER JOIN till.Register AS g
        ON g.LocationCode = b.LocationCode AND g.DeskNo = 1 + CAST(FLOOR(r.U * n.Tills) AS int);

    -- A till numbers whatever it issues in the order of time, and goes on where it was. A shift is opened with a note,
    -- and closed with a Z report and another note.
    INSERT INTO #Document (RegisterNo, DocumentNo, Day, IssuedAt, Kind, VisitId)
    SELECT
        e.RegisterNo,
        l.LastNo + ROW_NUMBER() OVER (PARTITION BY e.RegisterNo ORDER BY e.IssuedAt, e.VisitId, e.Step),
        e.Day,
        e.IssuedAt,
        e.Kind,
        e.VisitId
    FROM
        (
            SELECT v.RegisterNo, v.Day, v.PaidAt AS IssuedAt, s.Kind, v.VisitId, s.Step
            FROM #Visit AS v
            CROSS APPLY (VALUES (1, 'sale'), (2, 'cancel'), (3, 'sale')) AS s (Step, Kind)
            WHERE v.IsRungUpTwice = 1 OR s.Step = 3
            UNION ALL
            SELECT v.RegisterNo, v.Day, DATEADD(MINUTE, 60 + v.VisitId % 90, v.PaidAt), 'return', v.VisitId, 4
            FROM #Visit AS v
            WHERE v.ReturnedItemNo IS NOT NULL
            UNION ALL
            SELECT s.RegisterNo, s.Day, DATEADD(MINUTE, k.MinuteOfDay, s.Midnight), k.Kind, NULL, k.Step
            FROM (SELECT DISTINCT RegisterNo, Day, CAST(Day AS datetime2(0)) AS Midnight FROM #Visit) AS s
            CROSS APPLY
                (VALUES (1, 'open', 530), (2, 'Z report', 1265), (3, 'close', 1266)) AS k (Step, Kind, MinuteOfDay)
        ) AS e
    INNER JOIN
        (
            SELECT n.RegisterNo, MAX(n.No) AS LastNo
            FROM
                (
                    SELECT RegisterNo, LastNoBefore AS No FROM till.Register
                    UNION ALL
                    SELECT RegisterNo, LastNo FROM sim.TillPackage
                ) AS n
            GROUP BY n.RegisterNo
        ) AS l ON l.RegisterNo = e.RegisterNo;

    INSERT INTO #Line (RegisterNo, DocumentNo, Position, ItemNo, Pieces, UnitPrice, FullAmount, Amount)
    SELECT
        d.RegisterNo,
        d.DocumentNo,
        ROW_NUMBER() OVER (PARTITION BY d.RegisterNo, d.DocumentNo ORDER BY b.ItemNo),
        b.ItemNo,
        p.Pieces,
        b.UnitPrice,
        p.Pieces * b.UnitPrice,
        p.Pieces * b.UnitPrice * (1 - b.Discount)
    FROM #Document AS d
    INNER JOIN #Visit AS v ON v.VisitId = d.VisitId
    INNER JOIN #Basket AS b ON b.LocationCode = v.LocationCode AND b.Day = v.Day AND b.BasketNo = v.BasketNo
    -- What comes back was bought on top of what the ledger says, so that the two agree in the evening.
    CROSS APPLY
        (
            SELECT IIF(d.Kind = 'return', 1, b.Pieces + IIF(b.ItemNo = v.ReturnedItemNo, 1, 0)) AS Pieces
        ) AS p
    WHERE d.Kind = 'sale' OR (d.Kind = 'return' AND b.ItemNo = v.ReturnedItemNo);

    INSERT INTO #Total (RegisterNo, DocumentNo, Day, IsReturn, PaysByCard, FullAmount, Amount, Paid, Vat)
    SELECT
        d.RegisterNo,
        d.DocumentNo,
        d.Day,
        IIF(d.Kind = 'return', 1, 0),
        v.PaysByCard,
        l.FullAmount,
        l.Amount,
        IIF(v.PaysByCard = 1, l.Amount, ROUND(l.Amount * 2, 0) / 2),
        ROUND(l.Amount * 20 / 120, 2)
    FROM #Document AS d
    INNER JOIN #Visit AS v ON v.VisitId = d.VisitId
    INNER JOIN
        (
            SELECT RegisterNo, DocumentNo, SUM(FullAmount) AS FullAmount, SUM(Amount) AS Amount
            FROM #Line
            GROUP BY RegisterNo, DocumentNo
        ) AS l ON l.RegisterNo = d.RegisterNo AND l.DocumentNo = d.DocumentNo;

    -- What stays in the store.
    UPDATE d
    SET d.IsLate = 1
    FROM #Document AS d
    INNER JOIN till.Register AS g ON g.RegisterNo = d.RegisterNo
    WHERE
        g.DeskNo = 1
        AND
        (
            (g.LocationCode = N'S003' AND d.Day = DATEADD(DAY, 11, @FirstDay))
            OR
            (
                g.LocationCode = N'S002' AND d.Day = DATEADD(DAY, 17, @FirstDay)
                AND d.DocumentNo =
                (
                    SELECT MIN(o.DocumentNo)
                    FROM #Document AS o
                    WHERE o.RegisterNo = d.RegisterNo AND o.Day = d.Day AND o.Kind = 'sale'
                )
            )
        );

    EXEC sim.WriteTillFiles;

    COMMIT TRANSACTION;
END;
GO

-- Sends the files of a period to till.TakeDocuments, as the program in every store does. Now and then an answer gets
-- lost, and a till sends the same file again.
CREATE OR ALTER PROCEDURE sim.SendReceipts
    @FirstDay  date,
    @LastDay   date,
    @LateToo   bit = 0  -- 1 when every store has its connection again
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @PackageId int, @Content varbinary(max), @New int, @Known int;
    DECLARE @Sent int = 0, @AllNew int = 0, @AllKnown int = 0;

    DECLARE Package CURSOR LOCAL FAST_FORWARD FOR
    SELECT p.PackageId
    FROM sim.TillPackage AS p
    INNER JOIN util.Number AS n ON n.N <= IIF(p.PackageId % 20 = 0, 2, 1)
    WHERE p.Day >= @FirstDay AND p.Day <= @LastDay AND (p.IsLate = 0 OR @LateToo = 1)
    ORDER BY p.PackageId;

    OPEN Package;
    FETCH NEXT FROM Package INTO @PackageId;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SELECT @Content = Content FROM sim.TillPackage WHERE PackageId = @PackageId;
        EXEC till.TakeDocuments @Package = @Content, @New = @New OUTPUT, @Known = @Known OUTPUT;
        SELECT @Sent += 1, @AllNew += @New, @AllKnown += @Known;

        IF @Sent % 500 = 0
        BEGIN
            RAISERROR (N'%d files sent', 0, 1, @Sent) WITH NOWAIT;
        END;
        FETCH NEXT FROM Package INTO @PackageId;
    END;
    CLOSE Package;
    DEALLOCATE Package;

    SELECT
        @Sent AS FilesSent,
        @AllNew AS NewDocuments,
        @AllKnown AS DocumentsSentAgain,
        (
            SELECT COUNT(*)
            FROM sim.TillPackage
            WHERE Day >= @FirstDay AND Day <= @LastDay AND IsLate = 1 AND @LateToo = 0
        ) AS FilesStillInTheStores;
END;
GO
