-- The value of the stock against the general ledger.

-- The account that the goods of an item belong to in each place, by the setup and the item card as they are now.
CREATE OR ALTER VIEW rpt.StockAccount
AS
SELECT i.[No_] AS ItemNo, s.[Location Code] AS LocationCode, s.[Inventory Account] AS AccountNo
FROM nav.[Item] AS i
INNER JOIN nav.[Inventory Posting Setup] AS s ON s.[Invt_ Posting Group Code] = i.[Inventory Posting Group];
GO

-- What makes the value of the stock differ from the balances of its accounts at the end of a day. An amount above zero
-- is missing in the general ledger, one below zero is too much there, and together they are the whole difference:
--
--   not posted       the batch job has not taken the cost over yet
--   other day        the goods moved before the end of this day and were posted after it, or the other way round
--   other account    it was posted while the setup or the item card said something else
--   posted directly  an entry on the account that no goods stand behind
--   broken           the value entries say that they are posted and are not, or an entry has another amount than they
--                    have. ops.CheckLedgers finds them
CREATE OR ALTER PROCEDURE rpt.LedgerDifferences
    @OnDate  date
AS
BEGIN
    SET NOCOUNT ON;

    IF @OnDate IS NULL
    BEGIN;
        THROW 52001, 'Give the day to report on.', 1;
    END;

    DECLARE @NextDay date = DATEADD(DAY, 1, @OnDate);

    -- The goods behind each posting: when they moved, where, and the account they belong to now. A posting has two
    -- entries, and its value entries are related to both. The one on the account of the goods has the sign of the cost.
    CREATE TABLE #Posting
    (
        LedgerEntryNo  int             NOT NULL,
        LocationCode   nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        GoodsDate      date            NOT NULL,
        AccountNo      nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        Amount         decimal(19, 2)  NOT NULL
    );
    INSERT INTO #Posting (LedgerEntryNo, LocationCode, GoodsDate, AccountNo, Amount)
    SELECT
        g.[Entry No_], v.[Location Code], v.[Posting Date], COALESCE(a.AccountNo, N''), SUM(v.[Cost Posted to G_L])
    FROM nav.[Value Entry] AS v
    INNER JOIN nav.[G_L - Item Ledger Relation] AS r ON r.[Value Entry No_] = v.[Entry No_]
    INNER JOIN nav.[G_L Entry] AS g
        ON g.[Entry No_] = r.[G_L Entry No_] AND SIGN(g.[Amount]) = SIGN(v.[Cost Posted to G_L])
    LEFT JOIN rpt.StockAccount AS a ON a.ItemNo = v.[Item No_] AND a.LocationCode = v.[Location Code]
    GROUP BY g.[Entry No_], v.[Location Code], v.[Posting Date], COALESCE(a.AccountNo, N'')
    OPTION (MAXDOP 4);

    CREATE TABLE #Difference
    (
        Cause           varchar(20)     NOT NULL,
        AccountNo       nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        LocationCode    nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        OnDate          date            NOT NULL,
        Amount          decimal(19, 2)  NOT NULL,
        OtherAccountNo  nvarchar(20)    COLLATE DATABASE_DEFAULT NULL,
        OtherDay        date            NULL,
        Reference       nvarchar(200)   COLLATE DATABASE_DEFAULT NULL
    );

    -- The value entries say how much of their cost is posted. #Posting has what really is.
    WITH Goods AS
    (
        SELECT
            COALESCE(a.AccountNo, N'') AS AccountNo,
            t.[Location Code] AS LocationCode,
            CAST(t.[Posting Date] AS date) AS GoodsDate,
            SUM(t.[Cost Amount]) AS Cost,
            SUM(t.[Cost Posted]) AS Posted
        FROM nav.[Value Entry Totals] AS t
        LEFT JOIN rpt.StockAccount AS a ON a.ItemNo = t.[Item No_] AND a.LocationCode = t.[Location Code]
        WHERE t.[Posting Date] < @NextDay
        GROUP BY COALESCE(a.AccountNo, N''), t.[Location Code], CAST(t.[Posting Date] AS date)
    ),
    Found AS
    (
        SELECT AccountNo, LocationCode, GoodsDate, SUM(Amount) AS Amount
        FROM #Posting
        GROUP BY AccountNo, LocationCode, GoodsDate
    )
    INSERT INTO #Difference (Cause, AccountNo, LocationCode, OnDate, Amount)
    SELECT c.Cause, g.AccountNo, g.LocationCode, g.GoodsDate, c.Amount
    FROM Goods AS g
    LEFT JOIN Found AS f
        ON f.AccountNo = g.AccountNo AND f.LocationCode = g.LocationCode AND f.GoodsDate = g.GoodsDate
    CROSS APPLY
        (VALUES ('not posted', g.Cost - g.Posted), ('broken', g.Posted - COALESCE(f.Amount, 0))) AS c (Cause, Amount)
    WHERE c.Amount <> 0
    OPTION (RECOMPILE, MAXDOP 4);

    -- Postings that count on one side of the comparison only, or on both under different accounts.
    INSERT INTO #Difference (Cause, AccountNo, LocationCode, OnDate, Amount, OtherAccountNo, OtherDay)
    SELECT
        IIF(d.IsSameSide = 1, 'other account', 'other day'), side.AccountNo, p.LocationCode, side.OnDate, side.Amount,
        IIF(d.IsSameSide = 1, side.OtherAccountNo, NULL), IIF(d.IsSameSide = 1, NULL, side.OtherDay)
    FROM #Posting AS p
    INNER JOIN nav.[G_L Entry] AS g ON g.[Entry No_] = p.LedgerEntryNo
    CROSS APPLY (SELECT IIF(p.GoodsDate < @NextDay AND g.[Posting Date] < @NextDay, 1, 0) AS IsSameSide) AS d
    CROSS APPLY
        (
            VALUES
                (p.AccountNo, p.GoodsDate, p.Amount, g.[G_L Account No_], g.[Posting Date]),
                (g.[G_L Account No_], g.[Posting Date], -p.Amount, p.AccountNo, p.GoodsDate)
        ) AS side (AccountNo, OnDate, Amount, OtherAccountNo, OtherDay)
    WHERE side.OnDate < @NextDay AND (d.IsSameSide = 0 OR p.AccountNo <> g.[G_L Account No_]);

    -- Whatever else is on these accounts, and entries that have another amount than the goods behind them.
    WITH Behind AS
    (
        SELECT LedgerEntryNo, SUM(Amount) AS Amount
        FROM #Posting
        GROUP BY LedgerEntryNo
    ),
    OfGoods AS
    (
        SELECT [Inventory Account] AS AccountNo FROM nav.[Inventory Posting Setup]
        UNION
        SELECT g.[G_L Account No_] FROM Behind AS b INNER JOIN nav.[G_L Entry] AS g ON g.[Entry No_] = b.LedgerEntryNo
    )
    INSERT INTO #Difference (Cause, AccountNo, LocationCode, OnDate, Amount, Reference)
    SELECT
        IIF(b.LedgerEntryNo IS NULL, 'posted directly', 'broken'),
        g.[G_L Account No_],
        g.[Global Dimension 1 Code],
        g.[Posting Date],
        COALESCE(b.Amount, 0) - g.[Amount],
        CONCAT(g.[Document No_], N', ', g.[User ID], N': ', g.[Description])
    FROM nav.[G_L Entry] AS g
    LEFT JOIN Behind AS b ON b.LedgerEntryNo = g.[Entry No_]
    WHERE
        g.[Posting Date] < @NextDay
        AND g.[G_L Account No_] IN (SELECT AccountNo FROM OfGoods)
        AND g.[Amount] <> COALESCE(b.Amount, 0);

    SELECT
        Cause, AccountNo, LocationCode, MIN(OnDate) AS FirstDay, MAX(OnDate) AS LastDay, SUM(Amount) AS Amount,
        OtherAccountNo, OtherDay, Reference
    FROM #Difference
    GROUP BY Cause, AccountNo, LocationCode, OtherAccountNo, OtherDay, Reference
    ORDER BY AccountNo, Cause, LocationCode, OtherAccountNo, OtherDay, Reference;
END;
GO

-- The value of the stock at the end of a day against the balances of its accounts, and how much of the difference comes
-- from which cause. The row without an account has the goods that the setup has none for.
CREATE OR ALTER PROCEDURE rpt.StockAgainstLedger
    @OnDate  date
AS
BEGIN
    SET NOCOUNT ON;

    CREATE TABLE #Cause
    (
        Cause           varchar(20)     NOT NULL,
        AccountNo       nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        LocationCode    nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        FirstDay        date            NOT NULL,
        LastDay         date            NOT NULL,
        Amount          decimal(19, 2)  NOT NULL,
        OtherAccountNo  nvarchar(20)    COLLATE DATABASE_DEFAULT NULL,
        OtherDay        date            NULL,
        Reference       nvarchar(200)   COLLATE DATABASE_DEFAULT NULL
    );
    INSERT INTO #Cause
        (Cause, AccountNo, LocationCode, FirstDay, LastDay, Amount, OtherAccountNo, OtherDay, Reference)
    EXEC rpt.LedgerDifferences @OnDate = @OnDate;

    WITH Goods AS
    (
        SELECT COALESCE(a.AccountNo, N'') AS AccountNo, SUM(t.CostAmount) AS Amount
        FROM
            (
                SELECT [Item No_], [Location Code], SUM([Cost Amount]) AS CostAmount
                FROM nav.[Value Entry Totals]
                WHERE [Posting Date] < DATEADD(DAY, 1, @OnDate)
                GROUP BY [Item No_], [Location Code]
            ) AS t
        LEFT JOIN rpt.StockAccount AS a ON a.ItemNo = t.[Item No_] AND a.LocationCode = t.[Location Code]
        GROUP BY COALESCE(a.AccountNo, N'')
    ),
    Balance AS
    (
        SELECT [G_L Account No_] AS AccountNo, SUM([Amount]) AS Amount
        FROM nav.[G_L Entry Totals]
        WHERE [Posting Date] < DATEADD(DAY, 1, @OnDate)
        GROUP BY [G_L Account No_]
    ),
    Explained AS
    (
        SELECT
            AccountNo,
            SUM(IIF(Cause = 'not posted', Amount, 0)) AS NotPosted,
            SUM(IIF(Cause = 'other day', Amount, 0)) AS OtherDay,
            SUM(IIF(Cause = 'other account', Amount, 0)) AS OtherAccount,
            SUM(IIF(Cause = 'posted directly', Amount, 0)) AS PostedDirectly,
            SUM(IIF(Cause = 'broken', Amount, 0)) AS Broken
        FROM #Cause
        GROUP BY AccountNo
    ),
    Account AS
    (
        SELECT [Inventory Account] AS AccountNo FROM nav.[Inventory Posting Setup]
        UNION
        SELECT AccountNo FROM Explained
    )
    SELECT
        a.AccountNo,
        COALESCE(n.[Name], N'') AS AccountName,
        f.StockValue,
        f.Balance,
        f.StockValue - f.Balance AS Difference,
        COALESCE(c.NotPosted, 0) AS NotPosted,
        COALESCE(c.OtherDay, 0) AS OtherDay,
        COALESCE(c.OtherAccount, 0) AS OtherAccount,
        COALESCE(c.PostedDirectly, 0) AS PostedDirectly,
        COALESCE(c.Broken, 0) AS Broken
    FROM Account AS a
    LEFT JOIN nav.[G_L Account] AS n ON n.[No_] = a.AccountNo
    LEFT JOIN Goods AS g ON g.AccountNo = a.AccountNo
    LEFT JOIN Balance AS b ON b.AccountNo = a.AccountNo
    LEFT JOIN Explained AS c ON c.AccountNo = a.AccountNo
    CROSS APPLY
        (
            SELECT
                CAST(COALESCE(g.Amount, 0) AS decimal(19, 2)) AS StockValue,
                CAST(COALESCE(b.Amount, 0) AS decimal(19, 2)) AS Balance
        ) AS f
    ORDER BY a.AccountNo
    OPTION (RECOMPILE, MAXDOP 4);
END;
GO
