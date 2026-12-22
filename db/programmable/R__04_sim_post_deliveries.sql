-- The goods of one week: what the warehouse gets from its vendors on the Wednesday before, and what it
-- ships to the stores on the Friday, to arrive on the Monday. Both work by reorder point: nothing moves
-- until the stock is low, and then it is filled up. Stores are served in order of their number until the
-- warehouse runs out, which is the habit repl.CreateProposal exists to replace.
CREATE OR ALTER PROCEDURE sim.PostDeliveries
    @WeekNo  int,
    @Arrive  bit  -- 0 leaves the shipment on the road, as open transfer orders
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @Seed int, @Monday date;
    SELECT @Seed = Seed, @Monday = DATEADD(WEEK, @WeekNo, FirstMonday)
    FROM sim.LoadedCompany;

    DECLARE @Received date = DATEADD(DAY, -5, @Monday);
    DECLARE @Shipped date = DATEADD(DAY, -3, @Monday);
    DECLARE @MonthNo int = MONTH(DATEADD(WEEK, 1, @Monday));
    -- The first delivery also has to fill the shelves.
    DECLARE @WeeksToCover int = CASE WHEN @WeekNo = 0 THEN 10 ELSE 6 END;

    CREATE TABLE #Purchase
    (
        ItemNo      nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY,
        VendorNo    nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        Quantity    int             NOT NULL,
        CostAmount  decimal(19, 2)  NOT NULL
    );

    -- Cost creeps up 0.2% a week. Now and then a vendor delivers nothing.
    INSERT INTO #Purchase (ItemNo, VendorNo, Quantity, CostAmount)
    SELECT w.ItemNo, w.VendorNo, q.Quantity, q.Quantity * c.UnitCost
    FROM sim.WarehouseItem AS w
    INNER JOIN sim.Season AS s ON s.CategoryCode = w.CategoryCode AND s.MonthNo = @MonthNo
    CROSS APPLY sim.Uniform(@Seed, 'vendor', CONCAT(@WeekNo, N'|', w.VendorNo)) AS vendor
    CROSS APPLY sim.Uniform(@Seed, 'purchase', CONCAT(@WeekNo, N'|', w.ItemNo)) AS u
    CROSS APPLY
        (
            SELECT CAST(ROUND(w.BaseCost * (1 + 0.002 * @WeekNo) * (0.97 + 0.06 * u.U), 2) AS decimal(9, 2)) AS UnitCost
        ) AS c
    CROSS APPLY
        (
            SELECT
                4 * w.PackSize * CAST(
                    CEILING((@WeeksToCover * s.Factor * w.ChainWeeklyMean - w.Stock) / (4.0 * w.PackSize)) AS int
                ) AS Quantity
        ) AS q
    WHERE
        w.Stock < 2.5 * s.Factor * w.ChainWeeklyMean
        AND q.Quantity > 0
        AND (@WeekNo = 0 OR vendor.U >= 0.06);

    INSERT INTO sim.JournalLine
    (
        PostingDate, EntryType, DocumentType, DocumentNo, DocumentLineNo, OrderNo, SourceType, SourceNo,
        LocationCode, ItemNo, Quantity, CostAmount, SalesAmount, DiscountAmount, PurchaseAmount
    )
    SELECT
        @Received,
        0,
        5,
        CONCAT(N'PR', RIGHT(CONCAT(N'00000', (@WeekNo + 1) * 1000 + DENSE_RANK() OVER (ORDER BY VendorNo)), 6)),
        ROW_NUMBER() OVER (PARTITION BY VendorNo ORDER BY ItemNo) * 10000,
        N'',
        2,
        VendorNo,
        N'CENTRAL',
        ItemNo,
        Quantity,
        CostAmount,
        0,
        0,
        CostAmount
    FROM #Purchase
    ORDER BY VendorNo, ItemNo;

    UPDATE w
    SET w.Stock = w.Stock + p.Quantity, w.StockValue = w.StockValue + p.CostAmount
    FROM sim.WarehouseItem AS w
    INNER JOIN #Purchase AS p ON p.ItemNo = w.ItemNo;

    CREATE TABLE #Transfer
    (
        LocationCode  nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        ItemNo        nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        OrderNo       nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        OrderLineNo   int             NOT NULL,
        Quantity      int             NOT NULL,
        CostAmount    decimal(19, 2)  NOT NULL,
        PRIMARY KEY (LocationCode, ItemNo)
    );

    WITH Request AS
    (
        SELECT si.LocationCode, si.ItemNo, q.Quantity
        FROM sim.StoreItem AS si
        INNER JOIN sim.WarehouseItem AS w ON w.ItemNo = si.ItemNo
        INNER JOIN sim.Season AS s ON s.CategoryCode = w.CategoryCode AND s.MonthNo = @MonthNo
        CROSS APPLY
            (
                SELECT
                    w.PackSize * CAST(
                        CEILING((s.Factor * si.OrderUpTo - si.Stock) / (1.0 * w.PackSize)) AS int
                    ) AS Quantity
            ) AS q
        WHERE si.Stock <= s.Factor * si.ReorderPoint AND q.Quantity > 0
    ),
    Queue AS
    (
        SELECT
            LocationCode,
            ItemNo,
            Quantity,
            SUM(Quantity) OVER (PARTITION BY ItemNo ORDER BY LocationCode ROWS UNBOUNDED PRECEDING) AS Taken
        FROM Request
    )
    -- Each line's cost is the difference between two rounded running totals, so the lines of an item add
    -- up to the cent, and the shipment that empties the shelf takes all the value that was left.
    INSERT INTO #Transfer (LocationCode, ItemNo, OrderNo, OrderLineNo, Quantity, CostAmount)
    SELECT
        q.LocationCode,
        q.ItemNo,
        CONCAT(N'TO', RIGHT(CONCAT(N'00000', (@WeekNo + 1) * 100 + CAST(SUBSTRING(q.LocationCode, 2, 3) AS int)), 6)),
        ROW_NUMBER() OVER (PARTITION BY q.LocationCode ORDER BY q.ItemNo) * 10000,
        q.Quantity,
        ROUND(w.StockValue * q.Taken / w.Stock, 2) - ROUND(w.StockValue * (q.Taken - q.Quantity) / w.Stock, 2)
    FROM Queue AS q
    INNER JOIN sim.WarehouseItem AS w ON w.ItemNo = q.ItemNo
    WHERE q.Taken <= w.Stock;

    INSERT INTO sim.JournalLine
    (
        PostingDate, EntryType, DocumentType, DocumentNo, DocumentLineNo, OrderNo, SourceType, SourceNo,
        LocationCode, ItemNo, Quantity, CostAmount, SalesAmount, DiscountAmount, PurchaseAmount
    )
    SELECT
        @Shipped, 4, 9, REPLACE(t.OrderNo, N'TO', N'TS'), t.OrderLineNo, t.OrderNo, 0, N'',
        side.LocationCode, t.ItemNo, side.Direction * t.Quantity, side.Direction * t.CostAmount, 0, 0, 0
    FROM #Transfer AS t
    CROSS JOIN (VALUES (-1, N'CENTRAL'), (1, N'TRANSIT')) AS side (Direction, LocationCode)
    ORDER BY t.OrderNo, t.OrderLineNo, side.Direction;

    UPDATE w
    SET w.Stock = w.Stock - t.Quantity, w.StockValue = w.StockValue - t.CostAmount
    FROM sim.WarehouseItem AS w
    INNER JOIN
        (
            SELECT ItemNo, SUM(Quantity) AS Quantity, SUM(CostAmount) AS CostAmount
            FROM #Transfer
            GROUP BY ItemNo
        ) AS t ON t.ItemNo = w.ItemNo;

    IF @Arrive = 1
    BEGIN
        INSERT INTO sim.JournalLine
        (
            PostingDate, EntryType, DocumentType, DocumentNo, DocumentLineNo, OrderNo, SourceType, SourceNo,
            LocationCode, ItemNo, Quantity, CostAmount, SalesAmount, DiscountAmount, PurchaseAmount
        )
        SELECT
            @Monday, 4, 10, REPLACE(t.OrderNo, N'TO', N'TR'), t.OrderLineNo, t.OrderNo, 0, N'',
            side.LocationCode, t.ItemNo, side.Direction * t.Quantity, side.Direction * t.CostAmount, 0, 0, 0
        FROM #Transfer AS t
        CROSS APPLY (VALUES (-1, N'TRANSIT'), (1, t.LocationCode)) AS side (Direction, LocationCode)
        ORDER BY t.OrderNo, t.OrderLineNo, side.Direction;

        UPDATE si
        SET si.Stock = si.Stock + t.Quantity, si.StockValue = si.StockValue + t.CostAmount
        FROM sim.StoreItem AS si
        INNER JOIN #Transfer AS t ON t.LocationCode = si.LocationCode AND t.ItemNo = si.ItemNo;
    END;
    ELSE
    BEGIN
        INSERT INTO nav.[Transfer Header]
        (
            [No_], [Transfer-from Code], [Transfer-to Code], [Posting Date], [Shipment Date], [Receipt Date],
            [Status], [In-Transit Code], [Last Shipment No_]
        )
        SELECT DISTINCT
            OrderNo, N'CENTRAL', LocationCode, @Shipped, @Shipped, @Monday, 1, N'TRANSIT',
            REPLACE(OrderNo, N'TO', N'TS')
        FROM #Transfer;

        INSERT INTO nav.[Transfer Line]
        (
            [Document No_], [Line No_], [Item No_], [Quantity], [Quantity Shipped], [Quantity Received], [Status],
            [Description], [Outstanding Qty_ (Base)], [Unit of Measure Code], [Variant Code], [In-Transit Code],
            [Qty_ in Transit (Base)], [Transfer-from Code], [Transfer-to Code], [Shipment Date], [Receipt Date],
            [Derived From Line No_]
        )
        SELECT
            OrderNo, OrderLineNo, ItemNo, Quantity, Quantity, 0, 1, N'', 0, N'ШТ', N'', N'TRANSIT',
            Quantity, N'CENTRAL', LocationCode, @Shipped, @Monday, 0
        FROM #Transfer;
    END;

    EXEC sim.PostJournal;
END;
GO
