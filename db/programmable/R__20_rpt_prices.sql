-- Reports on prices. All of them ask price.BestPrice, so they show what a till and the web shop charge.

-- What a customer pays for each item on a day. Whoever walks into a store is the customer with the store's code, and
-- the list has the items that the store carries.
CREATE OR ALTER PROCEDURE rpt.PriceList
    @CustomerNo         nvarchar(20),
    @OnDate             date,
    @DiscountGroupCode  nvarchar(20) = NULL  -- of a card
AS
BEGIN
    SET NOCOUNT ON;

    IF @OnDate IS NULL
    BEGIN;
        THROW 52001, 'Give the day to report on.', 1;
    END;
    IF NOT EXISTS (SELECT 1 FROM nav.[Customer] WHERE [No_] = @CustomerNo)
    BEGIN;
        THROW 52005, 'There is no such customer. Every store has one with its own code.', 1;
    END;

    SELECT
        i.[No_] AS ItemNo,
        i.[Description] AS ItemDescription,
        CAST(p.UnitPrice AS decimal(19, 2)) AS UnitPrice,
        CAST(p.LineDiscountPercent AS decimal(9, 2)) AS DiscountPercent,
        p.Price,
        IIF(p.PriceSalesType IS NULL, N'item card', pw.Name) AS PriceFor,
        IIF(p.DiscountSalesType IS NULL, N'', dw.Name) AS DiscountFor,
        p.LastDay
    FROM nav.[Item] AS i
    CROSS APPLY price.BestPrice(i.[No_], N'', 1, @CustomerNo, @DiscountGroupCode, @OnDate) AS p
    CROSS APPLY price.ForWhom(p.PriceSalesType, p.PriceSalesCode) AS pw
    CROSS APPLY price.ForWhom(p.DiscountSalesType, p.DiscountSalesCode) AS dw
    WHERE
        i.[Blocked] = 0
        AND i.[Type] = 0
        AND
        (
            NOT EXISTS (SELECT 1 FROM nav.[Location] AS l WHERE l.[Code] = @CustomerNo)
            OR EXISTS
                (
                    SELECT 1
                    FROM nav.[Stockkeeping Unit] AS k
                    WHERE k.[Location Code] = @CustomerNo AND k.[Item No_] = i.[No_]
                )
        )
    ORDER BY i.[No_]
    OPTION (RECOMPILE, MAXDOP 4);
END;
GO

-- The price tags to change in a store before it opens on a day: whatever is on a tag, the usual price, the price to
-- pay or its last day, is not what it was the day before.
CREATE OR ALTER PROCEDURE rpt.PriceTags
    @LocationCode  nvarchar(10),
    @OnDate        date
AS
BEGIN
    SET NOCOUNT ON;

    IF @OnDate IS NULL
    BEGIN;
        THROW 52001, 'Give the day to report on.', 1;
    END;
    IF NOT EXISTS (SELECT 1 FROM nav.[Customer] WHERE [No_] = @LocationCode)
    BEGIN;
        THROW 52005, 'There is no such customer. Every store has one with its own code.', 1;
    END;

    SELECT
        i.[No_] AS ItemNo,
        i.[Description] AS ItemDescription,
        COALESCE(x.BarCode, N'') AS BarCode,
        CAST(n.UnitPrice AS decimal(19, 2)) AS UnitPrice,
        CAST(n.LineDiscountPercent AS decimal(9, 2)) AS DiscountPercent,
        n.Price,
        n.LastDay,
        o.Price AS OldPrice,
        CAST(COALESCE(s.[Quantity], 0) AS decimal(19, 5)) AS OnHandQty
    FROM nav.[Stockkeeping Unit] AS k
    INNER JOIN nav.[Item] AS i ON i.[No_] = k.[Item No_] AND i.[Blocked] = 0
    CROSS APPLY price.BestPrice(k.[Item No_], k.[Variant Code], 1, @LocationCode, NULL, @OnDate) AS n
    CROSS APPLY
        price.BestPrice(k.[Item No_], k.[Variant Code], 1, @LocationCode, NULL, DATEADD(DAY, -1, @OnDate)) AS o
    OUTER APPLY
        (
            SELECT MIN(r.[Cross-Reference No_]) AS BarCode
            FROM nav.[Item Cross Reference] AS r
            WHERE
                r.[Item No_] = k.[Item No_]
                AND r.[Variant Code] = k.[Variant Code]
                AND r.[Cross-Reference Type] = 3
                AND r.[Discontinue Bar Code] = 0
        ) AS x
    LEFT JOIN nav.[Stock] AS s
        ON s.[Item No_] = k.[Item No_] AND s.[Variant Code] = k.[Variant Code] AND s.[Location Code] = k.[Location Code]
    WHERE
        k.[Location Code] = @LocationCode
        -- EXCEPT compares nulls like values.
        AND EXISTS (SELECT n.UnitPrice, n.Price, n.LastDay EXCEPT SELECT o.UnitPrice, o.Price, o.LastDay)
    ORDER BY i.[No_], k.[Variant Code]
    OPTION (RECOMPILE, MAXDOP 4);
END;
GO

-- Why something costs what it costs: every price and discount line of an item, and what became of it. For whoever calls
-- and says that the new price does not work.
CREATE OR ALTER PROCEDURE rpt.ExplainPrice
    @ItemNo             nvarchar(20),
    @CustomerNo         nvarchar(20),
    @OnDate             date,
    @Quantity           decimal(15, 5) = 1,
    @DiscountGroupCode  nvarchar(20) = NULL,  -- of a card
    @VariantCode        nvarchar(10) = N''
AS
BEGIN
    SET NOCOUNT ON;

    IF @OnDate IS NULL
    BEGIN;
        THROW 52001, 'Give the day to report on.', 1;
    END;
    IF NOT EXISTS (SELECT 1 FROM nav.[Item] WHERE [No_] = @ItemNo)
    BEGIN;
        THROW 52006, 'There is no such item.', 1;
    END;
    IF NOT EXISTS (SELECT 1 FROM nav.[Customer] WHERE [No_] = @CustomerNo)
    BEGIN;
        THROW 52005, 'There is no such customer. Every store has one with its own code.', 1;
    END;

    WITH Best AS
    (
        SELECT
            UnitPrice, LineAmount, LastDay, PriceSalesType, PriceSalesCode, PriceStartingDate, PriceVariantCode,
            PriceUnitCode, PriceMinimumQty, DiscountGoodsType, DiscountSalesType, DiscountSalesCode,
            DiscountStartingDate, DiscountVariantCode, DiscountUnitCode, DiscountMinimumQty
        FROM price.BestPrice(@ItemNo, @VariantCode, @Quantity, @CustomerNo, @DiscountGroupCode, @OnDate)
    ),
    Line AS
    (
        SELECT
            1 AS Part, 'to pay' AS Kind, N'' AS ForWhom, NULL AS FirstDay, b.LastDay, @Quantity AS Quantity,
            CAST(b.LineAmount AS decimal(19, 2)) AS Value, 'the whole line' AS Verdict, 1 AS IsBest
        FROM Best AS b
        UNION ALL
        SELECT
            2, 'price', w.Name, NULLIF(l.StartingDate, '17530101'), l.EndingDate, l.MinimumQty,
            CAST(l.UnitPrice AS decimal(19, 2)),
            CASE
                WHEN l.Verdict <> 'valid' THEN l.Verdict
                WHEN a.IsBest = 1 THEN 'taken'
                ELSE 'not the lowest'
            END,
            a.IsBest
        FROM price.PriceLines(@ItemNo, @VariantCode, @Quantity, @CustomerNo, @OnDate) AS l
        CROSS JOIN Best AS b
        CROSS APPLY price.ForWhom(l.SalesType, l.SalesCode) AS w
        CROSS APPLY
            (
                SELECT
                    IIF(
                        l.Verdict = 'valid' AND l.SalesType = b.PriceSalesType AND l.SalesCode = b.PriceSalesCode
                        AND l.StartingDate = b.PriceStartingDate AND l.VariantCode = b.PriceVariantCode
                        AND l.UnitCode = b.PriceUnitCode AND l.MinimumQty = b.PriceMinimumQty, 1, 0
                    ) AS IsBest
            ) AS a
        UNION ALL
        SELECT
            2, 'price', N'item card', NULL, NULL, 0, CAST(i.[Unit Price] AS decimal(19, 2)),
            IIF(b.PriceSalesType IS NULL, 'taken', 'there is a price line'), IIF(b.PriceSalesType IS NULL, 1, 0)
        FROM nav.[Item] AS i
        CROSS JOIN Best AS b
        WHERE i.[No_] = @ItemNo
        UNION ALL
        SELECT
            3, 'discount %', IIF(l.GoodsType = 1, CONCAT(w.Name, N', items in ', l.GoodsCode), w.Name),
            NULLIF(l.StartingDate, '17530101'), l.EndingDate, l.MinimumQty,
            CAST(l.LineDiscountPercent AS decimal(19, 2)),
            CASE
                WHEN l.Verdict <> 'valid' THEN l.Verdict
                WHEN a.IsBest = 1 THEN 'taken'
                WHEN b.DiscountSalesType IS NULL THEN 'the price takes none'
                ELSE 'not the largest'
            END,
            a.IsBest
        FROM price.DiscountLines(@ItemNo, @VariantCode, @Quantity, @CustomerNo, @DiscountGroupCode, @OnDate) AS l
        CROSS JOIN Best AS b
        CROSS APPLY price.ForWhom(l.SalesType, l.SalesCode) AS w
        CROSS APPLY
            (
                SELECT
                    IIF(
                        l.Verdict = 'valid' AND l.GoodsType = b.DiscountGoodsType
                        AND l.SalesType = b.DiscountSalesType AND l.SalesCode = b.DiscountSalesCode
                        AND l.StartingDate = b.DiscountStartingDate AND l.VariantCode = b.DiscountVariantCode
                        AND l.UnitCode = b.DiscountUnitCode AND l.MinimumQty = b.DiscountMinimumQty, 1, 0
                    ) AS IsBest
            ) AS a
    )
    SELECT Kind, ForWhom, FirstDay, LastDay, CAST(Quantity AS decimal(9, 2)) AS FromQty, Value, Verdict
    FROM Line
    -- What counts is on top, and what is over at the end.
    ORDER BY Part ASC, IsBest DESC, IIF(Verdict = 'over', 1, 0) ASC, FirstDay DESC, ForWhom ASC, Value ASC;
END;
GO

-- What is wrong with the price and discount lines that are valid on a day or later. Navision takes them all without a
-- word.
CREATE OR ALTER PROCEDURE rpt.PriceProblems
    @OnDate  date
AS
BEGIN
    SET NOCOUNT ON;

    IF @OnDate IS NULL
    BEGIN;
        THROW 52001, 'Give the day to report on.', 1;
    END;

    CREATE TABLE #Problem
    (
        Problem       varchar(30)     NOT NULL,
        Goods         nvarchar(30)    COLLATE DATABASE_DEFAULT NOT NULL,
        ForWhom       nvarchar(40)    COLLATE DATABASE_DEFAULT NOT NULL,
        StartingDate  date            NOT NULL,
        EndingDate    date            NOT NULL,
        Value         decimal(19, 2)  NOT NULL,
        Detail        nvarchar(200)   COLLATE DATABASE_DEFAULT NOT NULL
    );

    -- Both kinds of lines in one form.
    WITH Line AS
    (
        SELECT
            'price' AS Kind, 0 AS GoodsType, [Item No_] AS GoodsCode, [Sales Type] AS SalesType,
            [Sales Code] AS SalesCode, [Starting Date] AS StartingDate, [Ending Date] AS EndingDate,
            [Currency Code] AS CurrencyCode, [Unit of Measure Code] AS UnitCode, [Price Includes VAT] AS HasVat,
            [Unit Price] AS Value
        FROM nav.[Sales Price]
        UNION ALL
        SELECT
            'discount', [Type], [Code], [Sales Type], [Sales Code], [Starting Date], [Ending Date], [Currency Code],
            [Unit of Measure Code], 1, [Line Discount _]
        FROM nav.[Sales Line Discount]
    )
    INSERT INTO #Problem (Problem, Goods, ForWhom, StartingDate, EndingDate, Value, Detail)
    SELECT
        p.Problem, CONCAT(IIF(l.GoodsType = 1, N'items in ', N''), l.GoodsCode), w.Name, l.StartingDate, l.EndingDate,
        l.Value, N''
    FROM Line AS l
    LEFT JOIN nav.[Item] AS i ON l.GoodsType = 0 AND i.[No_] = l.GoodsCode
    LEFT JOIN nav.[Item Discount Group] AS ig ON l.GoodsType = 1 AND ig.[Code] = l.GoodsCode
    LEFT JOIN nav.[Customer] AS c ON l.SalesType = 0 AND c.[No_] = l.SalesCode
    LEFT JOIN nav.[Customer Price Group] AS pg
        ON l.SalesType = 1 AND l.Kind = 'price' AND pg.[Code] = l.SalesCode
    LEFT JOIN nav.[Customer Discount Group] AS dg
        ON l.SalesType = 1 AND l.Kind = 'discount' AND dg.[Code] = l.SalesCode
    CROSS APPLY price.ForWhom(l.SalesType, l.SalesCode) AS w
    CROSS APPLY
        (
            VALUES
                ('unknown goods', IIF(COALESCE(i.[No_], ig.[Code]) IS NULL, 1, 0)),
                (
                    'unknown customer',
                    IIF(l.SalesType IN (0, 1) AND COALESCE(c.[No_], pg.[Code], dg.[Code]) IS NULL, 1, 0)
                ),
                ('ends before it starts', IIF(l.EndingDate <> '17530101' AND l.EndingDate < l.StartingDate, 1, 0)),
                ('no price', IIF(l.Kind = 'price' AND l.Value <= 0, 1, 0)),
                ('no discount', IIF(l.Kind = 'discount' AND l.Value NOT BETWEEN 0 AND 100, 1, 0)),
                -- What price.BestPrice leaves out, because this chain has nothing of the kind.
                (
                    'left out',
                    IIF(
                        l.SalesType = 3 OR l.CurrencyCode <> N'' OR l.HasVat = 0
                        OR l.UnitCode NOT IN (N'', COALESCE(i.[Base Unit of Measure], N'')), 1, 0
                    )
                )
        ) AS p (Problem, IsFound)
    WHERE p.IsFound = 1 AND (l.EndingDate = '17530101' OR l.EndingDate >= @OnDate);

    -- The lowest price wins. So a new and higher one changes nothing while the old one has no end.
    INSERT INTO #Problem (Problem, Goods, ForWhom, StartingDate, EndingDate, Value, Detail)
    SELECT
        'never taken',
        p.[Item No_],
        w.Name,
        p.[Starting Date],
        p.[Ending Date],
        p.[Unit Price],
        CONCAT(
            CAST(q.[Unit Price] AS decimal(19, 2)), N' for ', lower.Name, N' is valid at the same time',
            IIF(q.[Ending Date] = '17530101', N' and has no end', N'')
        )
    FROM nav.[Sales Price] AS p
    CROSS APPLY
        (
            SELECT TOP (1) o.[Unit Price], o.[Sales Type], o.[Sales Code], o.[Ending Date]
            FROM nav.[Sales Price] AS o
            WHERE
                o.[Item No_] = p.[Item No_]
                AND (o.[Sales Type] = 2 OR (o.[Sales Type] = p.[Sales Type] AND o.[Sales Code] = p.[Sales Code]))
                AND o.[Variant Code] = p.[Variant Code]
                AND o.[Currency Code] = p.[Currency Code]
                AND o.[Unit of Measure Code] = p.[Unit of Measure Code]
                AND o.[Price Includes VAT] = p.[Price Includes VAT]
                AND o.[Allow Line Disc_] >= p.[Allow Line Disc_]
                AND o.[Minimum Quantity] <= p.[Minimum Quantity]
                AND o.[Starting Date] <= p.[Starting Date]
                AND
                (
                    o.[Ending Date] = '17530101'
                    OR (p.[Ending Date] <> '17530101' AND o.[Ending Date] >= p.[Ending Date])
                )
                AND o.[Unit Price] > 0
                AND o.[Unit Price] < p.[Unit Price]
            ORDER BY o.[Unit Price] ASC
        ) AS q
    CROSS APPLY price.ForWhom(p.[Sales Type], p.[Sales Code]) AS w
    CROSS APPLY price.ForWhom(q.[Sales Type], q.[Sales Code]) AS lower
    WHERE p.[Ending Date] = '17530101' OR p.[Ending Date] >= @OnDate;

    -- The lowest price that anybody gets on this day, with a card or without, and what the item costs. Customers in the
    -- same groups pay the same, so one of them stands for all.
    WITH Buyer AS
    (
        SELECT
            c.CustomerNo,
            c.PriceGroupCode,
            c.VatGroupCode,
            g.Code AS CardCode
        FROM
            (
                SELECT
                    MIN([No_]) AS CustomerNo, [Customer Price Group] AS PriceGroupCode,
                    [VAT Bus_ Posting Group] AS VatGroupCode
                FROM nav.[Customer]
                GROUP BY
                    [Customer Price Group], [Customer Disc_ Group], [VAT Bus_ Posting Group], [Allow Line Disc_]
            ) AS c
        CROSS JOIN (SELECT NULL AS Code UNION ALL SELECT [Code] FROM nav.[Customer Discount Group]) AS g
    ),
    Offer AS
    (
        SELECT
            i.[No_] AS ItemNo,
            CONCAT(
                N'group ', b.PriceGroupCode, IIF(b.CardCode IS NULL, N'', CONCAT(N', card ', b.CardCode))
            ) AS ForWhom,
            p.Price,
            COALESCE(p.LastDay, '17530101') AS LastDay,
            CAST(p.Price / (1 + CAST(v.[VAT _] AS decimal(9, 5)) / 100) AS decimal(19, 2)) AS Net,
            CAST(i.[Unit Cost] AS decimal(19, 2)) AS UnitCost,
            ROW_NUMBER() OVER (PARTITION BY i.[No_] ORDER BY p.Price ASC, b.CardCode ASC, b.CustomerNo ASC) AS Place
        FROM nav.[Item] AS i
        CROSS JOIN Buyer AS b
        INNER JOIN nav.[VAT Posting Setup] AS v
            ON v.[VAT Bus_ Posting Group] = b.VatGroupCode AND v.[VAT Prod_ Posting Group] = i.[VAT Prod_ Posting Group]
        CROSS APPLY price.BestPrice(i.[No_], N'', 1, b.CustomerNo, b.CardCode, @OnDate) AS p
        WHERE i.[Blocked] = 0 AND i.[Type] = 0
    )
    INSERT INTO #Problem (Problem, Goods, ForWhom, StartingDate, EndingDate, Value, Detail)
    SELECT
        'below cost', ItemNo, ForWhom, @OnDate, LastDay, Price,
        CONCAT(Net, N' without VAT, and the item costs ', UnitCost)
    FROM Offer
    WHERE Place = 1 AND Net < UnitCost
    OPTION (MAXDOP 4);

    SELECT
        Problem, Goods, ForWhom, NULLIF(StartingDate, '17530101') AS FirstDay,
        NULLIF(EndingDate, '17530101') AS LastDay, Value, Detail
    FROM #Problem
    ORDER BY Problem, Goods, ForWhom, StartingDate, Value;
END;
GO

-- Sales that brought in another amount than the price list of the store says, day by day. Cards, web orders and three
-- pieces for a lower price are explained quickly. What is left is a cashier's markdown, or a till with old prices.
CREATE OR ALTER PROCEDURE rpt.SalesOffPriceList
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

    WITH Sold AS
    (
        SELECT
            [Location Code],
            [Item No_],
            [Variant Code],
            CAST([Posting Date] AS date) AS PostingDate,
            CAST(-SUM([Quantity]) AS decimal(15, 5)) AS Quantity,
            CAST(SUM([Sales Amount]) AS decimal(19, 2)) AS Amount
        FROM nav.[Value Entry Totals]
        WHERE
            [Item Ledger Entry Type] = 1
            AND [Posting Date] >= @FromDate
            AND [Posting Date] < DATEADD(DAY, 1, @ToDate)
            AND (@LocationCode IS NULL OR [Location Code] = @LocationCode)
        GROUP BY [Location Code], [Item No_], [Variant Code], CAST([Posting Date] AS date)
    )
    SELECT
        s.PostingDate,
        s.[Location Code] AS LocationCode,
        s.[Item No_] AS ItemNo,
        i.[Description] AS ItemDescription,
        s.Quantity,
        s.Amount,
        e.Amount AS ListAmount,
        CAST(s.Amount - e.Amount AS decimal(19, 2)) AS Difference
    FROM Sold AS s
    INNER JOIN nav.[Item] AS i ON i.[No_] = s.[Item No_]
    INNER JOIN nav.[Customer] AS c ON c.[No_] = s.[Location Code]
    INNER JOIN nav.[VAT Posting Setup] AS v
        ON v.[VAT Bus_ Posting Group] = c.[VAT Bus_ Posting Group]
        AND v.[VAT Prod_ Posting Group] = i.[VAT Prod_ Posting Group]
    CROSS APPLY price.BestPrice(s.[Item No_], s.[Variant Code], 1, s.[Location Code], NULL, s.PostingDate) AS p
    CROSS APPLY
        (
            SELECT CAST(s.Quantity * p.Price / (1 + CAST(v.[VAT _] AS decimal(9, 5)) / 100) AS decimal(19, 2)) AS Amount
        ) AS e
    -- A kopeck for each piece is rounding.
    WHERE ABS(s.Amount - e.Amount) > 0.01 * ABS(s.Quantity)
    ORDER BY ABS(s.Amount - e.Amount) DESC, s.PostingDate ASC, s.[Location Code] ASC, s.[Item No_] ASC
    OPTION (RECOMPILE, MAXDOP 4);
END;
GO
