-- What a stock count comes to: the differences, the items to count again, and the end of it, which leaves lines for
-- Navision's physical inventory journal.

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

-- Ends a count and writes its result down for good.
CREATE OR ALTER PROCEDURE cnt.CloseCount
    @StockCountId      int,
    @ClosedBy          nvarchar(50),
    @NotCountedIsZero  bit = 0  -- 1: what nobody scanned is gone. 0 stops here, in case a shelf was forgotten.
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @Items nvarchar(1000), @Message nvarchar(2048);

    CREATE TABLE #Result
    (
        ItemNo        nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        VariantCode   nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        BookQty       decimal(19, 5)  NOT NULL,
        CountedQty    int             NULL,
        MovedEntries  int             NOT NULL,
        PRIMARY KEY (ItemNo, VariantCode)
    );

    BEGIN TRY
        BEGIN TRANSACTION;

        -- Waits for scans that are being stored at this moment, and turns away those that come later.
        UPDATE cnt.StockCount
        SET Status = 'Closed', EndedAt = SYSUTCDATETIME(), EndedBy = @ClosedBy
        WHERE StockCountId = @StockCountId AND Status = 'Open';
        IF @@ROWCOUNT = 0
        BEGIN;
            THROW 57003, 'There is no such open count.', 1;
        END;

        INSERT INTO #Result (ItemNo, VariantCode, BookQty, CountedQty, MovedEntries)
        SELECT ItemNo, VariantCode, BookQty, CountedQty, MovedEntries
        FROM cnt.CountResult(@StockCountId)
        OPTION (RECOMPILE, MAXDOP 4);

        SELECT @Items = STRING_AGG(ItemNo, N', ') WITHIN GROUP (ORDER BY ItemNo)
        FROM (SELECT DISTINCT TOP (10) ItemNo FROM #Result WHERE MovedEntries > 0 ORDER BY ItemNo) AS m;
        IF @Items IS NOT NULL
        BEGIN;
            SET @Message = CONCAT(N'Goods were booked while they were being counted. Count them again: ', @Items);
            THROW 57006, @Message, 1;
        END;

        SELECT @Items = STRING_AGG(ItemNo, N', ') WITHIN GROUP (ORDER BY ItemNo)
        FROM (SELECT DISTINCT TOP (10) ItemNo FROM #Result WHERE CountedQty < 0 ORDER BY ItemNo) AS n;
        IF @Items IS NOT NULL
        BEGIN;
            SET @Message = CONCAT(N'More was taken back than was counted. Count these again: ', @Items);
            THROW 57007, @Message, 1;
        END;

        IF @NotCountedIsZero = 0 AND EXISTS (SELECT 1 FROM #Result WHERE CountedQty IS NULL)
        BEGIN;
            SET @Message = CONCAT(
                N'Items in the books that nobody has scanned: ',
                (SELECT COUNT(*) FROM #Result WHERE CountedQty IS NULL),
                N'. Count them, or close the count with what is not counted taken for zero.'
            );
            THROW 57008, @Message, 1;
        END;

        INSERT INTO cnt.StockCountLine
            (StockCountId, ItemNo, VariantCode, BookQty, CountedQty, WasScanned, UnitCost)
        SELECT
            @StockCountId,
            r.ItemNo,
            r.VariantCode,
            r.BookQty,
            COALESCE(r.CountedQty, 0),
            IIF(r.CountedQty IS NULL, 0, 1),
            COALESCE(i.[Unit Cost], 0)
        FROM #Result AS r
        LEFT JOIN nav.[Item] AS i ON i.[No_] = r.ItemNo;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- Drops a count that should not have been started. Its scans stay in the table and lead to nothing.
CREATE OR ALTER PROCEDURE cnt.CancelCount
    @StockCountId  int,
    @CancelledBy   nvarchar(50)
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    UPDATE cnt.StockCount
    SET Status = 'Cancelled', EndedAt = SYSUTCDATETIME(), EndedBy = @CancelledBy
    WHERE StockCountId = @StockCountId AND Status = 'Open';
    IF @@ROWCOUNT = 0
    BEGIN;
        THROW 57003, 'There is no such open count.', 1;
    END;
END;
GO

-- The differences of a closed count as lines for Navision's physical inventory journal. Posting them there corrects
-- the ledger; nothing here does.
CREATE OR ALTER PROCEDURE cnt.ListJournalLines
    @StockCountId  int
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM cnt.StockCount WHERE StockCountId = @StockCountId AND Status = 'Closed')
    BEGIN;
        THROW 57009, 'Close the count first.', 1;
    END;

    SELECT
        CAST(c.EndedAt AS date) AS PostingDate,
        CONCAT(N'COUNT', RIGHT(CONCAT(N'00000', c.StockCountId), 6)) AS DocumentNo,
        l.ItemNo,
        l.VariantCode,
        c.LocationCode,
        CASE WHEN l.DifferenceQty > 0 THEN 2 ELSE 3 END AS EntryType,  -- positive and negative adjustment
        ABS(l.DifferenceQty) AS Quantity,
        l.BookQty AS QtyCalculated,
        l.CountedQty AS QtyPhysInventory,
        l.UnitCost
    FROM cnt.StockCountLine AS l
    INNER JOIN cnt.StockCount AS c ON c.StockCountId = l.StockCountId
    WHERE l.StockCountId = @StockCountId AND l.DifferenceQty <> 0
    ORDER BY l.ItemNo, l.VariantCode;
END;
GO
