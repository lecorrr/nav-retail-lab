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
