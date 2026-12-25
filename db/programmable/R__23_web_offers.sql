-- What the web shop shows on its pages: the price of every item, and how many pieces can be ordered from each place.
-- The shop has a copy of its own and asks every few minutes what is new. An order is checked against the prices and the
-- stock of its own moment all the same.

-- Works the offer out again and writes down what has changed. Only those rows get a new version.
CREATE OR ALTER PROCEDURE web.RefreshOffers
    @CustomerNo  nvarchar(20) = N'WEB'  -- whose prices the shop shows
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @Today date = (SELECT CAST(Moment AS date) FROM util.LocalTime(SYSUTCDATETIME()));
    DECLARE @LockResult int, @Prices int, @Stocks int;

    CREATE TABLE #Price
    (
        ItemNo               nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL PRIMARY KEY,
        UnitPrice            decimal(19, 5)  NOT NULL,
        LineDiscountPercent  decimal(9, 5)   NOT NULL,
        Price                decimal(19, 2)  NOT NULL
    );
    CREATE TABLE #Stock
    (
        LocationCode  nvarchar(10)  COLLATE DATABASE_DEFAULT NOT NULL,
        ItemNo        nvarchar(20)  COLLATE DATABASE_DEFAULT NOT NULL,
        VariantCode   nvarchar(10)  COLLATE DATABASE_DEFAULT NOT NULL,
        AvailableQty  int           NOT NULL,
        PRIMARY KEY (LocationCode, ItemNo, VariantCode)
    );

    BEGIN TRY
        BEGIN TRANSACTION;

        -- Two at once could write older figures over newer ones.
        EXEC @LockResult = sys.sp_getapplock
            @Resource = N'web.RefreshOffers', @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 60000;
        IF @LockResult < 0
        BEGIN;
            THROW 58011, 'The offers are being refreshed already.', 1;
        END;

        INSERT INTO #Price (ItemNo, UnitPrice, LineDiscountPercent, Price)
        SELECT i.[No_], p.UnitPrice, p.LineDiscountPercent, p.Price
        FROM nav.[Item] AS i
        CROSS APPLY price.BestPrice(i.[No_], N'', 1, @CustomerNo, NULL, @Today) AS p
        WHERE i.[Blocked] = 0 AND i.[Type] = 0 AND p.UnitPrice > 0
        OPTION (MAXDOP 4);

        -- Item by item, because that is how the key of the open entries begins.
        INSERT INTO #Stock (LocationCode, ItemNo, VariantCode, AvailableQty)
        SELECT w.LocationCode, i.[No_], s.[Variant Code], FLOOR(f.Quantity)
        FROM nav.[Item] AS i
        CROSS APPLY
            (
                SELECT o.[Location Code], o.[Variant Code], o.[Quantity]
                FROM nav.[Stock] AS o
                WHERE o.[Item No_] = i.[No_]
            ) AS s
        INNER JOIN web.ServingLocation AS w ON w.LocationCode = s.[Location Code] AND w.TakesOrders = 1
        LEFT JOIN
            (
                SELECT LocationCode, ItemNo, VariantCode, SUM(Quantity) AS Quantity
                FROM stock.Promised
                GROUP BY LocationCode, ItemNo, VariantCode
            ) AS p ON p.LocationCode = w.LocationCode AND p.ItemNo = i.[No_] AND p.VariantCode = s.[Variant Code]
        CROSS APPLY (SELECT s.[Quantity] - COALESCE(p.Quantity, 0) - w.KeepBackQty AS Quantity) AS f
        WHERE i.[Blocked] = 0 AND i.[Type] = 0 AND f.Quantity >= 1
        OPTION (MAXDOP 4);

        UPDATE o
        SET
            o.UnitPrice = COALESCE(p.UnitPrice, o.UnitPrice),
            o.LineDiscountPercent = COALESCE(p.LineDiscountPercent, o.LineDiscountPercent),
            o.Price = COALESCE(p.Price, o.Price),
            o.IsForSale = IIF(p.ItemNo IS NULL, 0, 1)
        FROM web.OfferedPrice AS o
        LEFT JOIN #Price AS p ON p.ItemNo = o.ItemNo
        WHERE
            o.IsForSale <> IIF(p.ItemNo IS NULL, 0, 1)
            OR o.UnitPrice <> p.UnitPrice
            OR o.LineDiscountPercent <> p.LineDiscountPercent;
        SET @Prices = @@ROWCOUNT;

        INSERT INTO web.OfferedPrice (ItemNo, UnitPrice, LineDiscountPercent, Price, IsForSale)
        SELECT p.ItemNo, p.UnitPrice, p.LineDiscountPercent, p.Price, 1
        FROM #Price AS p
        WHERE NOT EXISTS (SELECT 1 FROM web.OfferedPrice AS o WHERE o.ItemNo = p.ItemNo);
        SET @Prices += @@ROWCOUNT;

        -- What is sold out stays, with a zero, so that the shop hears of it.
        UPDATE o
        SET o.AvailableQty = COALESCE(s.AvailableQty, 0)
        FROM web.OfferedStock AS o
        LEFT JOIN #Stock AS s
            ON s.LocationCode = o.LocationCode AND s.ItemNo = o.ItemNo AND s.VariantCode = o.VariantCode
        WHERE o.AvailableQty <> COALESCE(s.AvailableQty, 0);
        SET @Stocks = @@ROWCOUNT;

        INSERT INTO web.OfferedStock (LocationCode, ItemNo, VariantCode, AvailableQty)
        SELECT s.LocationCode, s.ItemNo, s.VariantCode, s.AvailableQty
        FROM #Stock AS s
        WHERE NOT EXISTS
            (
                SELECT 1
                FROM web.OfferedStock AS o
                WHERE o.LocationCode = s.LocationCode AND o.ItemNo = s.ItemNo AND o.VariantCode = s.VariantCode
            );
        SET @Stocks += @@ROWCOUNT;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        THROW;
    END CATCH;

    RAISERROR (N'web offers: %d prices and %d stocks have changed', 0, 1, @Prices, @Stocks);
END;
GO

-- Both lists give what has changed since a version, the oldest change first. The shop keeps the last version it has got
-- and asks with it the next time. With 0 it gets everything.
--
-- A version is given when a row is written, and seen when its transaction ends. Another transaction can end earlier
-- with a higher one. MIN_ACTIVE_ROWVERSION() stops the list before the first version that is still on its way, so a
-- change can come late and never be left out.
CREATE OR ALTER PROCEDURE web.ListPrices
    @SinceVersion  bigint = 0
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Until binary(8) = MIN_ACTIVE_ROWVERSION();

    SELECT
        ItemNo, UnitPrice, LineDiscountPercent, Price, IsForSale, CAST(Version AS bigint) AS Version
    FROM web.OfferedPrice
    WHERE Version > CAST(@SinceVersion AS binary(8)) AND Version < @Until
    ORDER BY Version;
END;
GO

CREATE OR ALTER PROCEDURE web.ListStock
    @SinceVersion  bigint = 0
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Until binary(8) = MIN_ACTIVE_ROWVERSION();

    SELECT LocationCode, ItemNo, VariantCode, AvailableQty, CAST(Version AS bigint) AS Version
    FROM web.OfferedStock
    WHERE Version > CAST(@SinceVersion AS binary(8)) AND Version < @Until
    ORDER BY Version;
END;
GO

GRANT EXECUTE ON web.ListPrices TO WebShop;
GRANT EXECUTE ON web.ListStock TO WebShop;
GO
