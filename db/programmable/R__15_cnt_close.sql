-- What a stock count comes to: the differences, and the items to count again.

-- What was found and what the ledger said. An item that the ledger moved after somebody had scanned it has to be
-- counted again, because nobody can tell whether the goods had moved as well.
CREATE OR ALTER FUNCTION cnt.CountResult
(
    @StockCountId  int
)
RETURNS TABLE
AS
RETURN
(
    WITH Counted AS
    (
        SELECT s.ItemNo, s.VariantCode, SUM(s.Quantity) AS Quantity, MIN(s.LedgerEntryNo) AS LedgerEntryNo
        FROM cnt.Scan AS s
        WHERE
            s.StockCountId = @StockCountId
            AND NOT EXISTS
                (
                    SELECT 1
                    FROM cnt.Recount AS r
                    WHERE
                        r.StockCountId = s.StockCountId
                        AND r.ItemNo = s.ItemNo
                        AND r.VariantCode = s.VariantCode
                        AND r.RecountNo > s.RecountNo
                )
        GROUP BY s.ItemNo, s.VariantCode
    ),
    Booked AS
    (
        SELECT t.[Item No_] AS ItemNo, t.[Variant Code] AS VariantCode, SUM(t.[Quantity]) AS Quantity
        FROM nav.[Item Ledger Entry Totals] AS t
        INNER JOIN cnt.StockCount AS c ON c.StockCountId = @StockCountId AND c.LocationCode = t.[Location Code]
        GROUP BY t.[Item No_], t.[Variant Code]
    ),
    -- Posted after the item's first scan, as far as the app that made it knew. Only the ledger's newest entries are
    -- read for this, and there are few.
    Moved AS
    (
        SELECT
            e.[Item No_] AS ItemNo,
            e.[Variant Code] AS VariantCode,
            SUM(e.[Quantity]) AS Quantity,
            COUNT(*) AS Entries
        FROM nav.[Item Ledger Entry] AS e
        INNER JOIN cnt.StockCount AS c ON c.StockCountId = @StockCountId AND c.LocationCode = e.[Location Code]
        INNER JOIN Counted AS s
            ON s.ItemNo = e.[Item No_] AND s.VariantCode = e.[Variant Code] AND s.LedgerEntryNo < e.[Entry No_]
        WHERE e.[Entry No_] > (SELECT MIN(LedgerEntryNo) FROM cnt.Scan WHERE StockCountId = @StockCountId)
        GROUP BY e.[Item No_], e.[Variant Code]
    )
    SELECT
        COALESCE(b.ItemNo, s.ItemNo) AS ItemNo,
        COALESCE(b.VariantCode, s.VariantCode) AS VariantCode,
        CAST(COALESCE(b.Quantity, 0) - COALESCE(m.Quantity, 0) AS decimal(19, 5)) AS BookQty,
        s.Quantity AS CountedQty,  -- null when nobody scanned the item
        CAST(COALESCE(m.Quantity, 0) AS decimal(19, 5)) AS MovedQty,
        COALESCE(m.Entries, 0) AS MovedEntries
    FROM Booked AS b
    FULL JOIN Counted AS s ON s.ItemNo = b.ItemNo AND s.VariantCode = b.VariantCode
    LEFT JOIN Moved AS m ON m.ItemNo = s.ItemNo AND m.VariantCode = s.VariantCode
    WHERE s.ItemNo IS NOT NULL OR b.Quantity <> 0
);
GO

-- Where shelf and ledger differ, the dearest first, and what cannot be said yet: items that nobody scanned, and items
-- that the ledger moved while they were being counted.
CREATE OR ALTER PROCEDURE cnt.ListDifferences
    @StockCountId  int
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Status varchar(10) = (SELECT Status FROM cnt.StockCount WHERE StockCountId = @StockCountId);
    IF @Status IS NULL
    BEGIN;
        THROW 57003, 'There is no such count.', 1;
    END;

    CREATE TABLE #Line
    (
        ItemNo         nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        VariantCode    nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        BookQty        decimal(19, 5)  NOT NULL,
        CountedQty     int             NULL,
        MovedQty       decimal(19, 5)  NOT NULL,
        DifferenceQty  decimal(19, 5)  NULL,
        UnitCost       decimal(19, 5)  NOT NULL,
        State          varchar(20)     NOT NULL,
        PRIMARY KEY (ItemNo, VariantCode)
    );

    IF @Status = 'Closed'
        INSERT INTO #Line (ItemNo, VariantCode, BookQty, CountedQty, MovedQty, DifferenceQty, UnitCost, State)
        SELECT
            ItemNo, VariantCode, BookQty, CountedQty, 0, DifferenceQty, UnitCost,
            CASE WHEN WasScanned = 1 THEN 'counted' ELSE 'not counted' END
        FROM cnt.StockCountLine
        WHERE StockCountId = @StockCountId AND DifferenceQty <> 0;
    ELSE
        INSERT INTO #Line (ItemNo, VariantCode, BookQty, CountedQty, MovedQty, DifferenceQty, UnitCost, State)
        SELECT
            r.ItemNo,
            r.VariantCode,
            r.BookQty,
            r.CountedQty,
            r.MovedQty,
            r.CountedQty - r.BookQty,
            COALESCE(i.[Unit Cost], 0),
            CASE
                WHEN r.CountedQty IS NULL THEN 'not counted'
                WHEN r.MovedEntries > 0 THEN 'moved'
                ELSE 'counted'
            END
        FROM cnt.CountResult(@StockCountId) AS r
        LEFT JOIN nav.[Item] AS i ON i.[No_] = r.ItemNo
        WHERE r.CountedQty IS NULL OR r.MovedEntries > 0 OR r.CountedQty <> r.BookQty
        OPTION (RECOMPILE, MAXDOP 4);

    SELECT
        l.ItemNo,
        l.VariantCode,
        COALESCE(i.[Description], N'') AS Description,
        l.BookQty,
        l.CountedQty,
        l.MovedQty,
        l.DifferenceQty,
        CAST(l.DifferenceQty * l.UnitCost AS decimal(19, 2)) AS DifferenceCost,
        CAST(l.BookQty * l.UnitCost AS decimal(19, 2)) AS BookCost,
        l.State
    FROM #Line AS l
    LEFT JOIN nav.[Item] AS i ON i.[No_] = l.ItemNo
    ORDER BY ABS(COALESCE(l.DifferenceQty, l.BookQty) * l.UnitCost) DESC, l.ItemNo ASC, l.VariantCode ASC;
END;
GO

-- Sends an item back to be counted again.
CREATE OR ALTER PROCEDURE cnt.RecountItem
    @StockCountId  int,
    @ItemNo        nvarchar(20),
    @VariantCode   nvarchar(10),
    @AskedBy       nvarchar(50)
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- One at a time for each count. Otherwise an app could hear of the second recount and never of the first.
        IF NOT EXISTS
            (SELECT 1 FROM cnt.StockCount WITH (UPDLOCK) WHERE StockCountId = @StockCountId AND Status = 'Open')
        BEGIN;
            THROW 57003, 'There is no such open count.', 1;
        END;
        IF NOT EXISTS (SELECT 1 FROM nav.[Item] WHERE [No_] = @ItemNo)
        BEGIN;
            THROW 57005, 'There is no such item.', 1;
        END;

        INSERT INTO cnt.Recount (StockCountId, ItemNo, VariantCode, AskedBy)
        VALUES (@StockCountId, @ItemNo, @VariantCode, @AskedBy);

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
