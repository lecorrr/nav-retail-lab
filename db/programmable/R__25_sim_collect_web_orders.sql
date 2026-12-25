-- Every customer comes for his web order. In a real company somebody hands over the goods and Navision posts the sale,
-- with the number of the order as External Document No. This posts the same entries.
CREATE OR ALTER PROCEDURE sim.CollectWebOrders
    @LocationCode  nvarchar(10) = NULL  -- null for all places
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @Orders int, @Pieces int;
    DECLARE @Today date = (SELECT CAST(Moment AS date) FROM util.LocalTime(SYSUTCDATETIME()));

    CREATE TABLE #Sale
    (
        WebOrderId    int             NOT NULL,
        LocationCode  nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        ItemNo        nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        VariantCode   nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        Units         int             NOT NULL,
        UnitsSoFar    int             NOT NULL,
        PRIMARY KEY (WebOrderId, ItemNo, VariantCode)
    );
    CREATE TABLE #Stock
    (
        LocationCode  nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        ItemNo        nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        VariantCode   nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        Quantity      int             NOT NULL,
        CostAmount    decimal(19, 2)  NOT NULL,
        PRIMARY KEY (LocationCode, ItemNo, VariantCode)
    );

    BEGIN TRANSACTION;

    INSERT INTO #Sale (WebOrderId, LocationCode, ItemNo, VariantCode, Units, UnitsSoFar)
    SELECT
        o.WebOrderId, o.LocationCode, l.ItemNo, l.VariantCode, l.Quantity - l.PostedQty,
        SUM(l.Quantity - l.PostedQty) OVER
        (
            PARTITION BY o.LocationCode, l.ItemNo, l.VariantCode
            ORDER BY o.WebOrderId ROWS UNBOUNDED PRECEDING
        )
    FROM web.WebOrder AS o WITH (UPDLOCK)
    INNER JOIN web.WebOrderLine AS l ON l.WebOrderId = o.WebOrderId
    WHERE
        o.Status = 'Open'
        AND o.LastDay >= @Today
        AND l.Quantity > l.PostedQty
        AND (@LocationCode IS NULL OR o.LocationCode = @LocationCode);

    INSERT INTO #Stock (LocationCode, ItemNo, VariantCode, Quantity, CostAmount)
    SELECT s.LocationCode, s.ItemNo, s.VariantCode, SUM(t.[Quantity]), SUM(t.[Cost Amount])
    FROM (SELECT DISTINCT LocationCode, ItemNo, VariantCode FROM #Sale) AS s
    INNER JOIN nav.[Value Entry Totals] AS t
        ON t.[Item No_] = s.ItemNo AND t.[Variant Code] = s.VariantCode AND t.[Location Code] = s.LocationCode
    GROUP BY s.LocationCode, s.ItemNo, s.VariantCode;

    IF EXISTS
        (
            SELECT 1
            FROM #Sale AS s
            LEFT JOIN #Stock AS h
                ON h.LocationCode = s.LocationCode AND h.ItemNo = s.ItemNo AND h.VariantCode = s.VariantCode
            WHERE s.UnitsSoFar > COALESCE(h.Quantity, 0)
        )
    BEGIN;
        THROW 53006, 'Some of the goods are not there. rpt.WebOrdersAtRisk shows whose.', 1;
    END;

    -- Cost and stock end at zero together: each sale takes the difference of two rounded parts of the value.
    INSERT INTO sim.JournalLine
    (
        PostingDate, EntryType, DocumentType, DocumentNo, DocumentLineNo, OrderNo, SourceType, SourceNo, LocationCode,
        ItemNo, Quantity, CostAmount, SalesAmount, DiscountAmount, PurchaseAmount, ExternalDocumentNo
    )
    SELECT
        @Today,
        1,
        2,
        CONCAT(N'WEB', RIGHT(CONCAT(N'00000', s.WebOrderId), 6)),
        ROW_NUMBER() OVER (PARTITION BY s.WebOrderId ORDER BY s.ItemNo) * 10000,
        N'',
        1,
        o.CustomerNo,
        s.LocationCode,
        s.ItemNo,
        -s.Units,
        ROUND(h.CostAmount * (s.UnitsSoFar - s.Units) / h.Quantity, 2)
        - ROUND(h.CostAmount * s.UnitsSoFar / h.Quantity, 2),
        ROUND(a.Paid / 1.2, 2),
        ROUND((s.Units * l.UnitPrice - a.Paid) / 1.2, 2),
        0,
        o.OrderNo
    FROM #Sale AS s
    INNER JOIN web.WebOrder AS o ON o.WebOrderId = s.WebOrderId
    INNER JOIN web.WebOrderLine AS l
        ON l.WebOrderId = s.WebOrderId AND l.ItemNo = s.ItemNo AND l.VariantCode = s.VariantCode
    INNER JOIN #Stock AS h
        ON h.LocationCode = s.LocationCode AND h.ItemNo = s.ItemNo AND h.VariantCode = s.VariantCode
    CROSS APPLY (SELECT CAST(l.LineAmount * s.Units / l.Quantity AS decimal(19, 2)) AS Paid) AS a
    ORDER BY s.WebOrderId, s.ItemNo;

    EXEC sim.PostJournal;

    -- First in, first out: the oldest open receipts are used up first.
    WITH Receipt AS
    (
        SELECT
            e.[Open],
            e.[Remaining Quantity],
            s.Units,
            SUM(e.[Remaining Quantity]) OVER
            (
                PARTITION BY e.[Location Code], e.[Item No_], e.[Variant Code]
                ORDER BY e.[Posting Date], e.[Entry No_] ROWS UNBOUNDED PRECEDING
            ) AS UpToHere
        FROM nav.[Item Ledger Entry] AS e
        INNER JOIN
            (
                SELECT LocationCode, ItemNo, VariantCode, SUM(Units) AS Units
                FROM #Sale
                GROUP BY LocationCode, ItemNo, VariantCode
            ) AS s
            ON s.LocationCode = e.[Location Code] AND s.ItemNo = e.[Item No_] AND s.VariantCode = e.[Variant Code]
        WHERE e.[Open] = 1 AND e.[Positive] = 1
    )
    UPDATE Receipt
    SET
        [Open] = IIF(UpToHere > Units, 1, 0),
        [Remaining Quantity] = IIF(UpToHere > Units, UpToHere - Units, 0)
    WHERE UpToHere - [Remaining Quantity] < Units;

    SELECT @Orders = COUNT(DISTINCT WebOrderId), @Pieces = COALESCE(SUM(Units), 0) FROM #Sale;

    COMMIT TRANSACTION;

    RAISERROR (N'web orders: %d collected, %d pieces', 0, 1, @Orders, @Pieces);
END;
GO
