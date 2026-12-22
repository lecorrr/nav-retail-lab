-- One week of sales in every store: one entry per store, item and day, the way a till's closing
-- statement posts them. Customers ask at random around the item's average, more on weekends, in season
-- and on promotion, and nobody can buy what is not on the shelf.
CREATE OR ALTER PROCEDURE sim.PostSales
    @WeekNo  int
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @Seed int, @Monday date;
    SELECT @Seed = Seed, @Monday = DATEADD(WEEK, @WeekNo, FirstMonday)
    FROM sim.LoadedCompany;

    CREATE TABLE #Sale
    (
        LocationCode    nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        ItemNo          nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        DayNo           int             NOT NULL,
        Units           int             NOT NULL,
        CostAmount      decimal(19, 2)  NOT NULL,
        SalesAmount     decimal(19, 2)  NOT NULL,
        DiscountAmount  decimal(19, 2)  NOT NULL,
        PRIMARY KEY (LocationCode, ItemNo, DayNo)
    );

    WITH Demand AS
    (
        SELECT si.LocationCode, si.ItemNo, d.DayNo, promo.Discount, asked.Units
        FROM sim.StoreItem AS si
        INNER JOIN sim.WarehouseItem AS w ON w.ItemNo = si.ItemNo
        CROSS JOIN
            (VALUES (0, 0.80), (1, 0.80), (2, 0.90), (3, 0.90), (4, 1.10), (5, 1.35), (6, 1.15)) AS d (DayNo, Factor)
        INNER JOIN sim.Season AS s
            ON s.CategoryCode = w.CategoryCode AND s.MonthNo = MONTH(DATEADD(DAY, d.DayNo, @Monday))
        CROSS APPLY sim.Uniform(@Seed, 'promotion', CONCAT(@WeekNo, N'|', si.ItemNo)) AS p
        CROSS APPLY
            (
                -- 8% of the items are on promotion in a week, at 10% to 30% off.
                SELECT CASE WHEN p.U < 0.08 THEN 0.10 + 0.05 * FLOOR(p.U / 0.016) ELSE 0 END AS Discount
            ) AS promo
        CROSS APPLY
            sim.Uniform(@Seed, 'sale', CONCAT(@WeekNo, N'|', d.DayNo, N'|', si.LocationCode, N'|', si.ItemNo)) AS u
        CROSS APPLY sim.Units(si.WeeklyMean / 7.0 * d.Factor * s.Factor * (1 + 3 * promo.Discount), u.U) AS asked
        WHERE si.Stock > 0 AND asked.Units > 0
    ),
    Queue AS
    (
        SELECT
            LocationCode,
            ItemNo,
            DayNo,
            Discount,
            Units,
            SUM(Units) OVER (PARTITION BY LocationCode, ItemNo ORDER BY DayNo ROWS UNBOUNDED PRECEDING) AS Asked
        FROM Demand
    ),
    Sold AS
    (
        SELECT
            q.LocationCode,
            q.ItemNo,
            q.DayNo,
            q.Discount,
            q.Asked - q.Units AS SoldBefore,
            CASE WHEN q.Asked <= si.Stock THEN q.Units ELSE si.Stock - (q.Asked - q.Units) END AS Units,
            si.Stock,
            si.StockValue
        FROM Queue AS q
        INNER JOIN sim.StoreItem AS si ON si.LocationCode = q.LocationCode AND si.ItemNo = q.ItemNo
        WHERE q.Asked - q.Units < si.Stock
    )
    INSERT INTO #Sale (LocationCode, ItemNo, DayNo, Units, CostAmount, SalesAmount, DiscountAmount)
    SELECT
        s.LocationCode,
        s.ItemNo,
        s.DayNo,
        s.Units,
        ROUND(s.StockValue * (s.SoldBefore + s.Units) / s.Stock, 2) - ROUND(s.StockValue * s.SoldBefore / s.Stock, 2),
        amounts.SalesAmount,
        amounts.DiscountAmount
    FROM Sold AS s
    INNER JOIN sim.WarehouseItem AS w ON w.ItemNo = s.ItemNo
    CROSS APPLY sim.SaleAmounts(s.Units, w.UnitPrice, s.Discount) AS amounts
    OPTION (MAXDOP 4);

    INSERT INTO sim.JournalLine
    (
        PostingDate, EntryType, DocumentType, DocumentNo, DocumentLineNo, OrderNo, SourceType, SourceNo,
        LocationCode, ItemNo, Quantity, CostAmount, SalesAmount, DiscountAmount, PurchaseAmount
    )
    SELECT
        d.PostingDate,
        1,
        2,
        CONCAT(s.LocationCode, N'-', CONVERT(char(6), d.PostingDate, 12)),
        ROW_NUMBER() OVER (PARTITION BY s.LocationCode, s.DayNo ORDER BY s.ItemNo) * 10000,
        N'',
        1,
        N'RETAIL',
        s.LocationCode,
        s.ItemNo,
        -s.Units,
        -s.CostAmount,
        s.SalesAmount,
        s.DiscountAmount,
        0
    FROM #Sale AS s
    CROSS APPLY (SELECT DATEADD(DAY, s.DayNo, @Monday) AS PostingDate) AS d
    ORDER BY s.DayNo, s.LocationCode, s.ItemNo;

    UPDATE si
    SET si.Stock = si.Stock - s.Units, si.StockValue = si.StockValue - s.CostAmount
    FROM sim.StoreItem AS si
    INNER JOIN
        (
            SELECT LocationCode, ItemNo, SUM(Units) AS Units, SUM(CostAmount) AS CostAmount
            FROM #Sale
            GROUP BY LocationCode, ItemNo
        ) AS s ON s.LocationCode = si.LocationCode AND s.ItemNo = si.ItemNo;

    EXEC sim.PostJournal;
END;
GO
