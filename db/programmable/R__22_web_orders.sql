-- What the web shop calls: it asks what an order would cost and whether the goods are there.
--
-- An order is JSON:
--
-- {"orderNo": "W-104501", "customerNo": "WEB", "discountGroup": "CLUB", "locationCode": "S001",
--  "lines": [{"itemNo": "100001", "variantCode": "", "quantity": 2, "amount": 2170.20}]}
--
-- The amount of a line is what the customer was shown, with VAT and less the discount. "discountGroup" is that of his
-- card. It can be missing, and so can "variantCode".

-- The lines of an order as they were sent. What cannot be read is null.
CREATE OR ALTER FUNCTION web.OrderedLines
(
    @Order  nvarchar(max)
)
RETURNS TABLE
AS
RETURN
(
    SELECT
        CAST(a.[key] AS int) AS Position,
        v.ItemNo,
        v.VariantCode,
        TRY_CAST(NULLIF(j.Quantity, N'') AS int) AS Quantity,
        TRY_CAST(NULLIF(j.Amount, N'') AS decimal(19, 2)) AS Amount,
        COUNT(*) OVER (PARTITION BY v.ItemNo, v.VariantCode) AS Times
    FROM OPENJSON(@Order, '$.lines') AS a
    OUTER APPLY OPENJSON(IIF(a.[type] = 5, a.[value], N'{}')) WITH  -- 5 is an object
        (
            ItemNo       nvarchar(100)  '$.itemNo',
            VariantCode  nvarchar(100)  '$.variantCode',
            Quantity     nvarchar(100)  '$.quantity',
            Amount       nvarchar(100)  '$.amount'
        ) AS j
    CROSS APPLY
        (SELECT COALESCE(j.ItemNo, N'') AS ItemNo, COALESCE(j.VariantCode, N'') AS VariantCode) AS v
);
GO

-- How many pieces of an item can still be promised from a place: what is in stock, less what belongs to somebody, less
-- what is kept back there.
CREATE OR ALTER FUNCTION web.FreeStock
(
    @LocationCode  nvarchar(10),
    @ItemNo        nvarchar(20),
    @VariantCode   nvarchar(10)
)
RETURNS TABLE
AS
RETURN
(
    SELECT CAST(IIF(q.Quantity > 0, FLOOR(q.Quantity), 0) AS int) AS Quantity
    FROM web.ServingLocation AS w
    OUTER APPLY
        (
            SELECT s.[Quantity]
            FROM nav.[Stock] AS s
            WHERE s.[Item No_] = @ItemNo AND s.[Variant Code] = @VariantCode AND s.[Location Code] = @LocationCode
        ) AS s
    OUTER APPLY
        (
            SELECT SUM(p.Quantity) AS Quantity
            FROM stock.Promised AS p
            WHERE p.LocationCode = @LocationCode AND p.ItemNo = @ItemNo AND p.VariantCode = @VariantCode
        ) AS p
    CROSS APPLY
        (SELECT COALESCE(s.[Quantity], 0) - COALESCE(p.Quantity, 0) - w.KeepBackQty AS Quantity) AS q
    WHERE w.LocationCode = @LocationCode
);
GO

-- The lines of an order with their prices, and for each whether it can be had, or why not. One statement, so that all
-- of it is as of one moment.
CREATE OR ALTER FUNCTION web.CheckedLines
(
    @Order              nvarchar(max),
    @LocationCode       nvarchar(10),
    @CustomerNo         nvarchar(20),
    @DiscountGroupCode  nvarchar(20),
    @OnDate             date
)
RETURNS TABLE
AS
RETURN
(
    SELECT
        l.Position,
        COALESCE(i.[No_], l.ItemNo) AS ItemNo,
        l.VariantCode,
        l.Quantity,
        l.Amount,
        p.UnitPrice,
        p.LineDiscountPercent,
        p.LineAmount,
        COALESCE(f.Quantity, 0) AS AvailableQty,
        CASE
            WHEN i.[No_] IS NULL OR LEN(l.VariantCode) > 10 THEN 'unknown item'
            WHEN i.[Blocked] = 1 OR i.[Type] <> 0 OR p.UnitPrice <= 0 THEN 'not for sale'
            WHEN l.Quantity IS NULL OR l.Quantity NOT BETWEEN 1 AND 999 THEN 'quantity'
            WHEN l.Times > 1 THEN 'repeated'
            WHEN l.Amount <> p.LineAmount THEN 'price'
            WHEN l.Quantity > COALESCE(f.Quantity, 0) THEN 'not enough'
            ELSE 'ok'
        END AS Outcome
    FROM web.OrderedLines(@Order) AS l
    LEFT JOIN nav.[Item] AS i ON i.[No_] = l.ItemNo
    OUTER APPLY
        price.BestPrice(
            i.[No_], l.VariantCode, IIF(l.Quantity BETWEEN 1 AND 999, l.Quantity, 1), @CustomerNo, @DiscountGroupCode,
            @OnDate
        ) AS p
    OUTER APPLY web.FreeStock(@LocationCode, i.[No_], l.VariantCode) AS f
);
GO

-- Reads what an order says besides its lines, and refuses one that makes no sense.
CREATE OR ALTER PROCEDURE web.ReadOrder
    @Order              nvarchar(max),
    @OrderNo            nvarchar(35) OUTPUT,
    @CustomerNo         nvarchar(20) OUTPUT,
    @DiscountGroupCode  nvarchar(20) OUTPUT,
    @LocationCode       nvarchar(10) OUTPUT,
    @TakesOrders        bit OUTPUT,
    @LastDay            date OUTPUT,
    @Today              date OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    IF @Order IS NULL OR ISJSON(@Order) = 0 OR LEFT(LTRIM(@Order), 1) <> N'{'
        OR LEFT(LTRIM(JSON_QUERY(@Order, '$.lines')), 1) <> N'[' OR JSON_QUERY(@Order, '$.lines') IS NULL
    BEGIN;
        THROW 58001, 'An order has to be a JSON object with an array of lines.', 1;
    END;
    IF (SELECT COUNT(*) FROM OPENJSON(@Order, '$.lines')) NOT BETWEEN 1 AND 100
    BEGIN;
        THROW 58002, 'An order has 1 to 100 lines.', 1;
    END;

    -- Navision keeps codes in capitals, and this number has to be found in its ledger again.
    DECLARE @SentNo nvarchar(4000) = UPPER(TRIM(JSON_VALUE(@Order, '$.orderNo')));
    SET @OrderNo = IIF(LEN(@SentNo) BETWEEN 1 AND 35, @SentNo, NULL);

    SELECT @CustomerNo = [No_] FROM nav.[Customer] WHERE [No_] = JSON_VALUE(@Order, '$.customerNo');
    IF @CustomerNo IS NULL
    BEGIN;
        THROW 58003, 'There is no such customer.', 1;
    END;

    IF NULLIF(JSON_VALUE(@Order, '$.discountGroup'), N'') IS NOT NULL
    BEGIN
        SELECT @DiscountGroupCode = [Code]
        FROM nav.[Customer Discount Group]
        WHERE [Code] = JSON_VALUE(@Order, '$.discountGroup');
        IF @DiscountGroupCode IS NULL
        BEGIN;
            THROW 58004, 'There is no such discount group.', 1;
        END;
    END;

    SELECT @Today = CAST(Moment AS date) FROM util.LocalTime(SYSUTCDATETIME());
    SELECT @LocationCode = LocationCode, @TakesOrders = TakesOrders, @LastDay = DATEADD(DAY, KeepDays, @Today)
    FROM web.ServingLocation
    WHERE LocationCode = JSON_VALUE(@Order, '$.locationCode');
    IF @LocationCode IS NULL
    BEGIN;
        THROW 58005, 'This place takes no web orders.', 1;
    END;
END;
GO

-- What an order would cost now, and whether the goods are there. It reserves nothing. Amounts are compared if there are
-- any.
CREATE OR ALTER PROCEDURE web.QuoteOrder
    @Order  nvarchar(max)
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @OrderNo nvarchar(35), @CustomerNo nvarchar(20), @DiscountGroupCode nvarchar(20);
    DECLARE @LocationCode nvarchar(10), @TakesOrders bit, @LastDay date, @Today date;
    EXEC web.ReadOrder
        @Order = @Order, @OrderNo = @OrderNo OUTPUT, @CustomerNo = @CustomerNo OUTPUT,
        @DiscountGroupCode = @DiscountGroupCode OUTPUT, @LocationCode = @LocationCode OUTPUT,
        @TakesOrders = @TakesOrders OUTPUT, @LastDay = @LastDay OUTPUT, @Today = @Today OUTPUT;
    IF @TakesOrders = 0
    BEGIN;
        THROW 58005, 'This place takes no web orders.', 1;
    END;

    SELECT
        COALESCE(@OrderNo, N'') AS OrderNo, 'Quote' AS Status, @LastDay AS LastDay, ItemNo, VariantCode, Quantity,
        0 AS PostedQty, UnitPrice, LineDiscountPercent, LineAmount, AvailableQty, Outcome
    FROM web.CheckedLines(@Order, @LocationCode, @CustomerNo, @DiscountGroupCode, @Today)
    ORDER BY Position;
END;
GO

-- The places where a customer can have his order, for the shop to offer.
CREATE OR ALTER PROCEDURE web.ListLocations
AS
BEGIN
    SET NOCOUNT ON;

    SELECT l.[Code] AS LocationCode, l.[Name] AS LocationName, l.[City] AS City, w.KeepDays
    FROM web.ServingLocation AS w
    INNER JOIN nav.[Location] AS l ON l.[Code] = w.LocationCode
    WHERE w.TakesOrders = 1
    ORDER BY l.[Code];
END;
GO

GRANT EXECUTE ON web.ListLocations TO WebShop;
GRANT EXECUTE ON web.QuoteOrder TO WebShop;
GO
