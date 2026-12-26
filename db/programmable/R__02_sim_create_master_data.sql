-- Stores, vendors, items and the stockkeeping units that say which store carries what.
CREATE OR ALTER PROCEDURE sim.CreateMasterData
    @ScaleName  varchar(10),
    @Seed       int
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @Stores int, @Items int, @ItemsPerStore int;
    SELECT @Stores = Stores, @Items = Items, @ItemsPerStore = ItemsPerStore
    FROM sim.Scale
    WHERE Name = @ScaleName;

    DECLARE @Created datetime = (SELECT FirstMonday FROM sim.LoadedCompany);

    INSERT INTO nav.[Location] ([Code], [Name], [City], [Country_Region Code], [Use As In-Transit])
    VALUES
        (N'CENTRAL', N'Центральний склад', N'Київ', N'UA', 0),
        (N'TRANSIT', N'Товари в дорозі', N'', N'UA', 1);

    INSERT INTO nav.[Location] ([Code], [Name], [City], [Country_Region Code], [Use As In-Transit])
    SELECT
        CONCAT(N'S', RIGHT(CONCAT(N'00', StoreNo), 3)),
        CONCAT(N'Магазин ', StoreNo, N', ', City),
        City,
        N'UA',
        0
    FROM sim.Store
    WHERE StoreNo <= @Stores;

    INSERT INTO nav.[Item Category]
        ([Code], [Parent Category], [Description], [Indentation], [Presentation Order], [Has Children])
    SELECT Code, N'', Description, 0, CategoryNo * 10000, 0
    FROM sim.Category;

    -- Multiplying by 37 modulo 100 spreads the categories over the item numbers.
    INSERT INTO sim.WarehouseItem
        (ItemNo, CategoryCode, VendorNo, UnitPrice, BaseCost, PackSize, Popularity, ChainWeeklyMean, Stock, StockValue)
    SELECT
        CONCAT(N'1', RIGHT(CONCAT(N'0000', n.N), 5)),
        c.Code,
        CONCAT(N'V', RIGHT(CONCAT(N'0', c.CategoryNo), 2), RIGHT(CONCAT(N'0', 1 + n.N % (1 + @Items / 400)), 2)),
        price.UnitPrice,
        ROUND(price.UnitPrice / 1.2 * c.CostShare * (0.95 + 0.10 * cost.U), 2),
        c.PackSize,
        0.25 + 3.0 * POWER(popularity.U, 4),
        0,
        0,
        0
    FROM util.Number AS n
    INNER JOIN sim.Category AS c
        ON (n.N * 37) % 100 >= c.ShareFrom AND (n.N * 37) % 100 < c.ShareTo
    CROSS APPLY sim.Uniform(@Seed, 'price', CAST(n.N AS nvarchar(10))) AS u
    CROSS APPLY sim.Uniform(@Seed, 'cost', CAST(n.N AS nvarchar(10))) AS cost
    CROSS APPLY sim.Uniform(@Seed, 'popularity', CAST(n.N AS nvarchar(10))) AS popularity
    CROSS APPLY
        (SELECT c.MinPrice * POWER(CAST(c.MaxPrice / c.MinPrice AS float), u.U) AS Amount) AS raw
    CROSS APPLY
        (
            SELECT CAST(CASE WHEN raw.Amount >= 100 THEN ROUND(raw.Amount, -1) - 1 ELSE ROUND(raw.Amount, 0) END
                AS decimal(9, 2)) AS UnitPrice
        ) AS price
    WHERE n.N <= @Items;

    INSERT INTO nav.[Vendor]
        ([No_], [Name], [Search Name], [Vendor Posting Group], [Currency Code], [Country_Region Code], [Blocked])
    SELECT DISTINCT
        VendorNo,
        CONCAT(N'Постачальник ', VendorNo),
        CONCAT(N'ПОСТАЧАЛЬНИК ', VendorNo),
        N'DOMESTIC',
        N'',
        N'UA',
        0
    FROM sim.WarehouseItem;

    INSERT INTO nav.[Item]
    (
        [No_], [Description], [Search Description], [Base Unit of Measure], [Type], [Inventory Posting Group],
        [Unit Price], [Costing Method], [Unit Cost], [Last Direct Cost], [Vendor No_], [Vendor Item No_], [Blocked],
        [Last Date Modified], [Price Includes VAT], [Gen_ Prod_ Posting Group], [VAT Prod_ Posting Group],
        [Order Multiple], [Item Category Code], [Item Disc_ Group], [Tariff No_], [Country_Region of Origin Code]
    )
    SELECT
        w.ItemNo,
        CONCAT(c.Description, N' ', w.ItemNo),
        UPPER(CONCAT(c.Description, N' ', w.ItemNo)),
        N'ШТ',
        0,
        N'RESALE',
        w.UnitPrice,
        3,  -- average cost
        w.BaseCost,
        w.BaseCost,
        w.VendorNo,
        N'',
        CASE WHEN CAST(w.ItemNo AS int) % 97 = 0 THEN 1 ELSE 0 END,
        @Created,
        1,
        N'RETAIL',
        N'VAT20',
        w.PackSize,
        w.CategoryCode,
        N'',  -- sim.CreatePriceLists knows it
        N'',  -- and sim.AddTaxData the last two
        N''
    FROM sim.WarehouseItem AS w
    INNER JOIN sim.Category AS c ON c.Code = w.CategoryCode;

    INSERT INTO nav.[Item Cross Reference]
    (
        [Item No_], [Variant Code], [Unit of Measure], [Cross-Reference Type], [Cross-Reference Type No_],
        [Cross-Reference No_], [Description], [Discontinue Bar Code]
    )
    SELECT i.[No_], N'', i.[Base Unit of Measure], 3, N'', b.BarCode, N'', 0
    FROM nav.[Item] AS i
    CROSS APPLY sim.BarCode(i.[No_]) AS b;

    -- A store carries its share of the range, popular items more often than the rest.
    WITH Ranked AS
    (
        SELECT
            CONCAT(N'S', RIGHT(CONCAT(N'00', s.StoreNo), 3)) AS LocationCode,
            w.ItemNo,
            CAST(c.WeeklyMean * w.Popularity * s.Weight AS decimal(12, 4)) AS WeeklyMean,
            w.PackSize,
            ROW_NUMBER() OVER (PARTITION BY s.StoreNo ORDER BY u.U / w.Popularity, w.ItemNo) AS Place
        FROM sim.Store AS s
        CROSS JOIN sim.WarehouseItem AS w
        INNER JOIN sim.Category AS c ON c.Code = w.CategoryCode
        CROSS APPLY sim.Uniform(@Seed, 'range', CONCAT(s.StoreNo, N'|', w.ItemNo)) AS u
        WHERE s.StoreNo <= @Stores
    )
    INSERT INTO sim.StoreItem (LocationCode, ItemNo, WeeklyMean, ReorderPoint, OrderUpTo, Stock, StockValue)
    SELECT
        LocationCode,
        ItemNo,
        WeeklyMean,
        CAST(FLOOR(1.5 * WeeklyMean) AS int),
        CASE WHEN CEILING(3.5 * WeeklyMean) > PackSize THEN CAST(CEILING(3.5 * WeeklyMean) AS int) ELSE PackSize END,
        0,
        0
    FROM Ranked
    WHERE Place <= @ItemsPerStore;

    UPDATE w
    SET w.ChainWeeklyMean = s.WeeklyMean
    FROM sim.WarehouseItem AS w
    INNER JOIN (SELECT ItemNo, SUM(WeeklyMean) AS WeeklyMean FROM sim.StoreItem GROUP BY ItemNo) AS s
        ON s.ItemNo = w.ItemNo;

    INSERT INTO nav.[Stockkeeping Unit]
    (
        [Location Code], [Item No_], [Variant Code], [Vendor No_], [Reorder Point], [Maximum Inventory],
        [Last Date Modified], [Safety Stock Quantity], [Order Multiple], [Replenishment System],
        [Reordering Policy], [Transfer-from Code]
    )
    SELECT
        s.LocationCode, s.ItemNo, N'', w.VendorNo, s.ReorderPoint, s.OrderUpTo,
        @Created, 0, w.PackSize, 2, 2, N'CENTRAL'
    FROM sim.StoreItem AS s
    INNER JOIN sim.WarehouseItem AS w ON w.ItemNo = s.ItemNo
    UNION ALL
    SELECT N'CENTRAL', w.ItemNo, N'', w.VendorNo, 0, 0, @Created, 0, w.PackSize * 4, 0, 2, N''
    FROM sim.WarehouseItem AS w;
END;
GO
