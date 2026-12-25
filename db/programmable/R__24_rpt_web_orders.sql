-- Reports on web orders, for the stores and for whoever talks to the customers.

-- What a store has to take off its shelves and put aside, the oldest order first.
CREATE OR ALTER PROCEDURE rpt.OpenWebOrders
    @LocationCode  nvarchar(10) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        o.LocationCode,
        o.OrderNo,
        t.Moment AS PlacedAt,
        o.LastDay,
        l.ItemNo,
        COALESCE(i.[Description], N'') AS ItemDescription,
        l.Quantity - l.PostedQty AS Quantity,
        l.LineAmount
    FROM web.WebOrder AS o
    INNER JOIN web.WebOrderLine AS l ON l.WebOrderId = o.WebOrderId
    LEFT JOIN nav.[Item] AS i ON i.[No_] = l.ItemNo
    CROSS APPLY util.LocalTime(o.PlacedAt) AS t
    WHERE
        o.Status = 'Open'
        AND o.LastDay >= (SELECT CAST(n.Moment AS date) FROM util.LocalTime(SYSUTCDATETIME()) AS n)
        AND l.Quantity > l.PostedQty
        AND (@LocationCode IS NULL OR o.LocationCode = @LocationCode)
    ORDER BY o.LocationCode, o.WebOrderId, l.ItemNo, l.VariantCode;
END;
GO

-- Orders whose goods are no longer there. An order is only taken when they are, but afterwards a till can sell them, or
-- a stock count finds fewer. Whoever ordered first keeps his goods.
CREATE OR ALTER PROCEDURE rpt.WebOrdersAtRisk
AS
BEGIN
    SET NOCOUNT ON;

    WITH Reserved AS
    (
        SELECT
            o.WebOrderId,
            o.OrderNo,
            o.LocationCode,
            o.LastDay,
            l.ItemNo,
            l.VariantCode,
            l.Quantity - l.PostedQty AS Quantity,
            SUM(l.Quantity - l.PostedQty) OVER
            (
                PARTITION BY o.LocationCode, l.ItemNo, l.VariantCode
                ORDER BY o.WebOrderId ROWS UNBOUNDED PRECEDING
            ) AS QuantitySoFar
        FROM web.WebOrder AS o
        INNER JOIN web.WebOrderLine AS l ON l.WebOrderId = o.WebOrderId
        WHERE
            o.Status = 'Open'
            AND o.LastDay >= (SELECT CAST(n.Moment AS date) FROM util.LocalTime(SYSUTCDATETIME()) AS n)
            AND l.Quantity > l.PostedQty
    )
    SELECT
        r.LocationCode,
        r.ItemNo,
        COALESCE(i.[Description], N'') AS ItemDescription,
        CAST(h.Quantity AS decimal(19, 5)) AS OnHandQty,
        r.OrderNo,
        r.LastDay,
        r.Quantity,
        CAST(IIF(r.QuantitySoFar - h.Quantity < r.Quantity, r.QuantitySoFar - h.Quantity, r.Quantity) AS decimal(19, 5))
            AS MissingQty
    FROM Reserved AS r
    OUTER APPLY
        (
            SELECT s.[Quantity]
            FROM nav.[Stock] AS s
            WHERE
                s.[Item No_] = r.ItemNo
                AND s.[Variant Code] = r.VariantCode
                AND s.[Location Code] = r.LocationCode
        ) AS s
    CROSS APPLY (SELECT COALESCE(s.[Quantity], 0) AS Quantity) AS h
    LEFT JOIN nav.[Item] AS i ON i.[No_] = r.ItemNo
    WHERE r.QuantitySoFar > h.Quantity
    ORDER BY r.LocationCode, r.ItemNo, r.VariantCode, r.WebOrderId;
END;
GO
