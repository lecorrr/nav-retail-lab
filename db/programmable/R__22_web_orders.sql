-- What the web shop calls: it asks what an order would cost and whether the goods are there, places it, looks at it and
-- cancels it. The goods of an order that was placed are reserved.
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

-- The same lines again, from the JSON that web.PlaceOrder has kept them in.
CREATE OR ALTER FUNCTION web.KeptLines
(
    @Lines  nvarchar(max)
)
RETURNS TABLE
AS
RETURN
(
    SELECT
        Position, ItemNo, VariantCode, Quantity, UnitPrice, LineDiscountPercent, LineAmount, AvailableQty, Outcome
    FROM OPENJSON(@Lines) WITH
        (
            Position             int,
            ItemNo               nvarchar(100),
            VariantCode          nvarchar(100),
            Quantity             int,
            UnitPrice            decimal(19, 5),
            LineDiscountPercent  decimal(9, 5),
            LineAmount           decimal(19, 2),
            AvailableQty         int,
            Outcome              varchar(20)
        )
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

-- An order as it stands: one row for each line, in the form of web.QuoteOrder.
CREATE OR ALTER PROCEDURE web.GetOrder
    @OrderNo  nvarchar(35)
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM web.WebOrder WHERE OrderNo = UPPER(TRIM(@OrderNo)))
    BEGIN;
        THROW 58008, 'There is no such order.', 1;
    END;

    SELECT
        o.OrderNo, o.Status, o.LastDay, l.ItemNo, l.VariantCode, l.Quantity, l.PostedQty, l.UnitPrice,
        l.LineDiscountPercent, l.LineAmount, CAST(NULL AS int) AS AvailableQty, 'ok' AS Outcome
    FROM web.WebOrder AS o
    INNER JOIN web.WebOrderLine AS l ON l.WebOrderId = o.WebOrderId
    WHERE o.OrderNo = UPPER(TRIM(@OrderNo))
    ORDER BY l.ItemNo, l.VariantCode;
END;
GO

-- Reserves the goods of an order, all of them or none. An order that is refused leaves nothing behind: every line says
-- what is wrong with it, and the shop can send the order again with the same number.
--
-- An order that was placed before is not placed again. Its answer is that of web.GetOrder. So a shop that got no answer
-- sends the same order until it gets one.
CREATE OR ALTER PROCEDURE web.PlaceOrder
    @Order  nvarchar(max)
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @OrderNo nvarchar(35), @CustomerNo nvarchar(20), @DiscountGroupCode nvarchar(20);
    DECLARE @LocationCode nvarchar(10), @TakesOrders bit, @LastDay date, @Today date;
    DECLARE @WebOrderId int, @ItemNo nvarchar(20), @Resource nvarchar(255), @LockResult int;
    -- What web.CheckedLines says, as JSON. A temporary table for each order would be easier to read. But with many
    -- orders at once, creating them in tempdb is what the orders would wait for most.
    DECLARE @Lines nvarchar(max);
    DECLARE Items CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT i.[No_]
        FROM web.OrderedLines(@Order) AS l
        INNER JOIN nav.[Item] AS i ON i.[No_] = l.ItemNo
        ORDER BY i.[No_];

    EXEC web.ReadOrder
        @Order = @Order, @OrderNo = @OrderNo OUTPUT, @CustomerNo = @CustomerNo OUTPUT,
        @DiscountGroupCode = @DiscountGroupCode OUTPUT, @LocationCode = @LocationCode OUTPUT,
        @TakesOrders = @TakesOrders OUTPUT, @LastDay = @LastDay OUTPUT, @Today = @Today OUTPUT;
    IF @OrderNo IS NULL
    BEGIN;
        THROW 58006, 'An order needs a number of 1 to 35 characters.', 1;
    END;

    OPEN Items;
    FETCH NEXT FROM Items INTO @ItemNo;

    BEGIN TRY
        BEGIN TRANSACTION;

        EXEC @LockResult = sys.sp_getapplock
            @Resource = N'stock.Promised', @LockMode = 'Shared', @LockOwner = 'Transaction', @LockTimeout = 10000;

        -- Whoever wants the same item from the same place waits here. The items are locked in the order of their
        -- numbers, so no two orders can each hold what the other waits for.
        WHILE @@FETCH_STATUS = 0 AND @LockResult >= 0
        BEGIN
            SET @Resource = CONCAT(N'stock.Promised ', @LocationCode, N' ', @ItemNo);
            EXEC @LockResult = sys.sp_getapplock
                @Resource = @Resource, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 10000;
            FETCH NEXT FROM Items INTO @ItemNo;
        END;
        IF @LockResult < 0
        BEGIN;
            THROW 58009, 'Too many orders for the same goods at this moment. Send the order again.', 1;
        END;

        -- Only now: an order with the same goods that came a moment earlier is there to be seen.
        SELECT @WebOrderId = WebOrderId FROM web.WebOrder WHERE OrderNo = @OrderNo;
        -- A store that has stopped taking orders still answers for those it has.
        IF @WebOrderId IS NULL AND @TakesOrders = 0
        BEGIN;
            THROW 58005, 'This place takes no web orders.', 1;
        END;
        IF @WebOrderId IS NULL
        BEGIN
            SET @Lines =
                (
                    SELECT
                        Position, ItemNo, VariantCode, Quantity, UnitPrice, LineDiscountPercent, LineAmount,
                        AvailableQty, IIF(Outcome = 'ok' AND Amount IS NULL, 'price', Outcome) AS Outcome
                    FROM web.CheckedLines(@Order, @LocationCode, @CustomerNo, @DiscountGroupCode, @Today)
                    FOR JSON PATH
                );

            IF NOT EXISTS (SELECT 1 FROM web.KeptLines(@Lines) WHERE Outcome <> 'ok')
            BEGIN
                INSERT INTO web.WebOrder
                    (OrderNo, CustomerNo, DiscountGroupCode, LocationCode, LastDay, LedgerEntryNo)
                SELECT
                    @OrderNo, @CustomerNo, COALESCE(@DiscountGroupCode, N''), @LocationCode, @LastDay,
                    COALESCE(MAX([Entry No_]), 0)
                FROM nav.[Item Ledger Entry];
                SET @WebOrderId = SCOPE_IDENTITY();

                INSERT INTO web.WebOrderLine
                    (WebOrderId, ItemNo, VariantCode, Quantity, UnitPrice, LineDiscountPercent, LineAmount)
                SELECT @WebOrderId, ItemNo, VariantCode, Quantity, UnitPrice, LineDiscountPercent, LineAmount
                FROM web.KeptLines(@Lines)
                -- For the foreign key SQL Server looks the order up, or reads all orders when it expects many lines.
                -- The second would wait for every order that is being placed, and they for this one.
                OPTION (LOOP JOIN);
            END;
        END;
        -- The same number has to mean the same order.
        ELSE IF NOT EXISTS
            (
                SELECT 1
                FROM web.WebOrder
                WHERE
                    WebOrderId = @WebOrderId
                    AND CustomerNo = @CustomerNo
                    AND DiscountGroupCode = COALESCE(@DiscountGroupCode, N'')
                    AND LocationCode = @LocationCode
            )
            OR EXISTS
            (
                SELECT ItemNo, VariantCode, Quantity, Amount FROM web.OrderedLines(@Order)
                EXCEPT
                SELECT ItemNo, VariantCode, Quantity, LineAmount FROM web.WebOrderLine WHERE WebOrderId = @WebOrderId
            )
            OR EXISTS
            (
                SELECT ItemNo, VariantCode, Quantity, LineAmount FROM web.WebOrderLine WHERE WebOrderId = @WebOrderId
                EXCEPT
                SELECT ItemNo, VariantCode, Quantity, Amount FROM web.OrderedLines(@Order)
            )
        BEGIN;
            THROW 58007, 'Another order has this number.', 1;
        END;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        -- Two orders with one number came at the same moment, and have no item in common that would have kept them
        -- apart.
        IF ERROR_NUMBER() = 2601
        BEGIN;
            THROW 58007, 'Another order has this number.', 1;
        END;
        IF ERROR_NUMBER() = 1205  -- a deadlock
        BEGIN;
            THROW 58009, 'Too many orders for the same goods at this moment. Send the order again.', 1;
        END;
        THROW;
    END CATCH;

    IF @WebOrderId IS NOT NULL
        EXEC web.GetOrder @OrderNo = @OrderNo;
    ELSE
        SELECT
            @OrderNo AS OrderNo, 'Refused' AS Status, CAST(NULL AS date) AS LastDay, ItemNo, VariantCode, Quantity,
            0 AS PostedQty, UnitPrice, LineDiscountPercent, LineAmount, AvailableQty, Outcome
        FROM web.KeptLines(@Lines)
        ORDER BY Position;
END;
GO

-- Gives the goods of an order back. Cancelling twice does no harm, and neither does cancelling what has expired.
CREATE OR ALTER PROCEDURE web.CancelOrder
    @OrderNo  nvarchar(35),
    @Reason   nvarchar(100) = N''
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @Status varchar(10);

    UPDATE web.WebOrder
    SET Status = 'Cancelled', EndedAt = SYSUTCDATETIME(), Reason = COALESCE(@Reason, N'')
    WHERE OrderNo = UPPER(TRIM(@OrderNo)) AND Status = 'Open';

    SELECT @Status = Status FROM web.WebOrder WHERE OrderNo = UPPER(TRIM(@OrderNo));
    IF @Status IS NULL
    BEGIN;
        THROW 58008, 'There is no such order.', 1;
    END;
    IF @Status = 'Done'
    BEGIN;
        THROW 58010, 'The customer has the goods already.', 1;
    END;
END;
GO

-- Brings the orders up to date. Navision's ledger says which goods have gone out: its entries have the number of the
-- order as External Document No. An order whose goods are all gone is done, and one that nobody came for has expired.
--
-- A job runs this every few minutes. Between a posting and the next run the goods count as sold and as reserved. That
-- costs an order at worst, and never promises anything twice.
CREATE OR ALTER PROCEDURE web.SettleOrders
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @Done int, @Expired int;
    DECLARE @FirstEntryNo int = (SELECT MIN(LedgerEntryNo) FROM web.WebOrder WHERE Status = 'Open');

    CREATE TABLE #Posted
    (
        WebOrderId   int           NOT NULL,
        ItemNo       nvarchar(20)  COLLATE DATABASE_DEFAULT NOT NULL,
        VariantCode  nvarchar(10)  COLLATE DATABASE_DEFAULT NOT NULL,
        Quantity     int           NOT NULL,
        PRIMARY KEY (WebOrderId, ItemNo, VariantCode)
    );
    -- Navision has no key on the number, so this reads every entry since the oldest open order: a few days of trade.
    INSERT INTO #Posted (WebOrderId, ItemNo, VariantCode, Quantity)
    SELECT o.WebOrderId, e.[Item No_], e.[Variant Code], -SUM(e.[Quantity])
    FROM nav.[Item Ledger Entry] AS e
    INNER JOIN web.WebOrder AS o
        ON o.OrderNo = e.[External Document No_] AND o.LedgerEntryNo < e.[Entry No_] AND o.Status = 'Open'
    WHERE e.[Entry No_] > @FirstEntryNo AND e.[Entry Type] = 1
    GROUP BY o.WebOrderId, e.[Item No_], e.[Variant Code];

    BEGIN TRY
        BEGIN TRANSACTION;

        -- More than was ordered can go out, and some of it can come back.
        WITH Found AS
        (
            SELECT
                l.PostedQty,
                CASE
                    WHEN p.Quantity < 0 THEN 0
                    WHEN p.Quantity > l.Quantity THEN l.Quantity
                    ELSE p.Quantity
                END AS Quantity
            FROM web.WebOrderLine AS l
            INNER JOIN #Posted AS p
                ON p.WebOrderId = l.WebOrderId AND p.ItemNo = l.ItemNo AND p.VariantCode = l.VariantCode
        )
        UPDATE Found SET PostedQty = Quantity WHERE PostedQty <> Quantity;

        UPDATE o
        SET o.Status = 'Done', o.EndedAt = SYSUTCDATETIME()
        FROM web.WebOrder AS o
        WHERE
            o.Status = 'Open'
            AND NOT EXISTS
                (SELECT 1 FROM web.WebOrderLine AS l WHERE l.WebOrderId = o.WebOrderId AND l.PostedQty < l.Quantity);
        SET @Done = @@ROWCOUNT;

        UPDATE o
        SET o.Status = 'Expired', o.EndedAt = SYSUTCDATETIME()
        FROM web.WebOrder AS o
        WHERE
            o.Status = 'Open'
            AND o.LastDay < (SELECT CAST(t.Moment AS date) FROM util.LocalTime(SYSUTCDATETIME()) AS t);
        SET @Expired = @@ROWCOUNT;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        THROW;
    END CATCH;

    RAISERROR (N'web orders: %d done, %d expired', 0, 1, @Done, @Expired);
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
GRANT EXECUTE ON web.PlaceOrder TO WebShop;
GRANT EXECUTE ON web.GetOrder TO WebShop;
GRANT EXECUTE ON web.CancelOrder TO WebShop;
GO
