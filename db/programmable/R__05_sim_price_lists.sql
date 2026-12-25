-- What the company's goods cost whom, and where web orders are served. The promotions of the weeks that are over are
-- those that the sales were posted at. What is new begins on the Monday after the last day of trade: dearer goods,
-- prices of their own for the stores in Kyiv, a sale before New Year, and next week's promotions.
CREATE OR ALTER PROCEDURE sim.CreatePriceLists
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @Seed int, @FirstMonday date, @NextMonday date, @Weeks int, @NoDate datetime = '17530101';
    SELECT
        @Seed = c.Seed, @FirstMonday = c.FirstMonday, @NextMonday = DATEADD(DAY, 1, c.LastDate), @Weeks = s.Weeks
    FROM sim.LoadedCompany AS c
    INNER JOIN sim.Scale AS s ON s.Name = c.ScaleName;

    BEGIN TRANSACTION;

    INSERT INTO nav.[Customer Price Group] ([Code], [Description])
    VALUES
        (N'KYIV', N'Магазини в Києві'),
        (N'REGIONS', N'Магазини в інших містах'),
        (N'WEB', N'Інтернет-магазин');
    INSERT INTO nav.[Customer Discount Group] ([Code], [Description]) VALUES (N'CLUB', N'Картка клубу');
    INSERT INTO nav.[Item Discount Group] ([Code], [Description])
    VALUES
        (N'CLUB', N'Знижка за карткою клубу'),
        (N'DIAPERS', N'Знижка від трьох упаковок');
    INSERT INTO nav.[VAT Posting Setup] ([VAT Bus_ Posting Group], [VAT Prod_ Posting Group], [VAT _])
    VALUES (N'DOMESTIC', N'VAT20', 20);

    INSERT INTO nav.[Customer]
        ([No_], [Name], [Customer Price Group], [Customer Disc_ Group], [VAT Bus_ Posting Group], [Allow Line Disc_])
    SELECT
        [Code], CONCAT(N'Покупці: ', [Name]), IIF([City] = N'Київ', N'KYIV', N'REGIONS'), N'', N'DOMESTIC', 1
    FROM nav.[Location]
    WHERE [Code] LIKE N'S[0-9][0-9][0-9]'
    UNION ALL
    SELECT N'WEB', N'Покупці інтернет-магазину', N'WEB', N'', N'DOMESTIC', 1;

    UPDATE nav.[Item]
    SET [Item Disc_ Group] =
        CASE
            WHEN [Item Category Code] = N'DIAPERS' THEN N'DIAPERS'
            WHEN [Item Category Code] IN (N'FOOD', N'STROLLERS') THEN N''
            ELSE N'CLUB'
        END;

    -- The weekly promotions, and one week more than there was trade.
    INSERT INTO nav.[Sales Line Discount]
    (
        [Type], [Code], [Sales Type], [Sales Code], [Starting Date], [Currency Code], [Variant Code],
        [Unit of Measure Code], [Minimum Quantity], [Line Discount _], [Ending Date]
    )
    SELECT
        0, w.ItemNo, 2, N'', DATEADD(WEEK, n.N - 1, @FirstMonday), N'', N'', N'', 0,
        ROUND(100 * p.Discount, 0), DATEADD(DAY, 6, DATEADD(WEEK, n.N - 1, @FirstMonday))
    FROM sim.WarehouseItem AS w
    CROSS JOIN util.Number AS n
    CROSS APPLY sim.Promotion(@Seed, n.N - 1, w.ItemNo) AS p
    WHERE n.N <= @Weeks + 1 AND p.Discount > 0
    UNION ALL
    -- 5% with the card of the club, and 8% for three packs of diapers.
    SELECT 1, N'CLUB', 1, N'CLUB', @NoDate, N'', N'', N'', 0, 5, @NoDate
    UNION ALL
    SELECT 1, N'DIAPERS', 2, N'', @NextMonday, N'', N'', N'', 3, 8, @NoDate;

    -- Prices end in a nine, as on the item cards.
    WITH Drawn AS
    (
        SELECT
            w.ItemNo,
            w.CategoryCode,
            CAST(w.UnitPrice AS float) AS UnitPrice,
            dearer.U AS Dearer,
            kyiv.U AS Kyiv,
            sale.U AS Sale
        FROM sim.WarehouseItem AS w
        CROSS APPLY sim.Uniform(@Seed, 'dearer', w.ItemNo) AS dearer
        CROSS APPLY sim.Uniform(@Seed, 'kyiv', w.ItemNo) AS kyiv
        CROSS APPLY sim.Uniform(@Seed, 'sale', w.ItemNo) AS sale
    ),
    Line AS
    (
        -- 5% of the items become dearer by 4% to 10%.
        SELECT
            ItemNo, 2 AS SalesType, N'' AS SalesCode, @NextMonday AS StartingDate, @NoDate AS EndingDate,
            UnitPrice * (1.04 + 1.2 * Dearer) AS Price, 1 AS TakesDiscount, UnitPrice AS OldPrice
        FROM Drawn
        WHERE Dearer < 0.05
        UNION ALL
        -- Some of these have an old price line, and nobody has given it an end. The new price will never be taken, and
        -- rpt.PriceProblems says so.
        SELECT ItemNo, 2, N'', @FirstMonday, @NoDate, UnitPrice, 1, NULL
        FROM Drawn
        WHERE Dearer < 0.01
        UNION ALL
        SELECT ItemNo, 1, N'KYIV', @NextMonday, @NoDate, UnitPrice * 1.05, 1, UnitPrice
        FROM Drawn
        WHERE Kyiv < 0.10
        UNION ALL
        SELECT ItemNo, 1, N'WEB', @NoDate, @NoDate, UnitPrice * 0.97, 1, NULL
        FROM Drawn
        WHERE CategoryCode = N'STROLLERS'
        UNION ALL
        -- The sale before New Year: toys at a third off, and no other discount on top.
        SELECT ItemNo, 2, N'', @NextMonday, DATEADD(DAY, 10, @NextMonday), UnitPrice * 0.67, 0, NULL
        FROM Drawn
        WHERE CategoryCode = N'TOYS' AND Sale < 0.08 AND Dearer >= 0.05
    )
    INSERT INTO nav.[Sales Price]
    (
        [Item No_], [Sales Type], [Sales Code], [Starting Date], [Currency Code], [Variant Code],
        [Unit of Measure Code], [Minimum Quantity], [Unit Price], [Price Includes VAT], [Ending Date],
        [Allow Line Disc_]
    )
    SELECT
        l.ItemNo, l.SalesType, l.SalesCode, l.StartingDate, N'', N'', N'', 0,
        -- Rounding must not leave a price that rises where it was.
        IIF(r.Price <= l.OldPrice, l.OldPrice + IIF(l.OldPrice >= 100, 10, 1), r.Price), 1, l.EndingDate,
        l.TakesDiscount
    FROM Line AS l
    CROSS APPLY
        (
            SELECT CAST(IIF(l.Price >= 100, ROUND(l.Price, -1) - 1, ROUND(l.Price, 0)) AS decimal(9, 2)) AS Price
        ) AS r;

    -- A store keeps one piece of everything back, and an order for three days. The warehouse keeps nothing back.
    INSERT INTO web.ServingLocation (LocationCode, TakesOrders, KeepBackQty, KeepDays)
    SELECT [Code], 1, IIF([Code] = N'CENTRAL', 0, 1), IIF([Code] = N'CENTRAL', 7, 3)
    FROM nav.[Location]
    WHERE [Use As In-Transit] = 0;

    COMMIT TRANSACTION;
END;
GO

-- A company that an older version has loaded gets its price lists here.
IF EXISTS (SELECT 1 FROM sim.LoadedCompany WHERE FinishedAt IS NOT NULL) AND NOT EXISTS (SELECT 1 FROM nav.[Customer])
    EXEC sim.CreatePriceLists;
GO
