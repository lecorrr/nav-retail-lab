-- Counting, for the app in stocktaking/: a supervisor starts a count in a store, and people scan what is on the
-- shelves. What comes out of it is in R__15_cnt_close.sql.
--
-- The hard part is time. Goods can move while people count, and a scan can arrive hours after it was made. So every
-- scan says what the app had last heard from the server: the ledger's newest entry and the newest recount.

-- Whether the app should offer what only a supervisor may do. The server refuses it to everybody else in any case.
CREATE OR ALTER PROCEDURE cnt.GetRights
AS
BEGIN
    SET NOCOUNT ON;

    SELECT CAST(COALESCE(HAS_PERMS_BY_NAME(N'cnt.CloseCount', 'OBJECT', 'EXECUTE'), 0) AS bit) AS MaySupervise;
END;
GO

-- Where a count can be started, and whether one is under way.
CREATE OR ALTER PROCEDURE cnt.ListLocations
AS
BEGIN
    SET NOCOUNT ON;

    SELECT l.[Code] AS LocationCode, l.[Name] AS LocationName, COALESCE(c.StockCountId, 0) AS OpenStockCountId
    FROM nav.[Location] AS l
    LEFT JOIN cnt.StockCount AS c ON c.LocationCode = l.[Code] AND c.Status = 'Open'
    WHERE l.[Use As In-Transit] = 0
    ORDER BY l.[Code];
END;
GO

CREATE OR ALTER PROCEDURE cnt.StartCount
    @LocationCode  nvarchar(10),
    @StartedBy     nvarchar(50)
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    IF NOT EXISTS (SELECT 1 FROM nav.[Location] WHERE [Code] = @LocationCode AND [Use As In-Transit] = 0)
    BEGIN;
        THROW 57001, 'There is no such place to count.', 1;
    END;

    BEGIN TRY
        INSERT INTO cnt.StockCount (LocationCode, StartedBy) VALUES (@LocationCode, @StartedBy);
    END TRY
    BEGIN CATCH
        IF ERROR_NUMBER() = 2601
        BEGIN;
            THROW 57002, 'This place is being counted already.', 1;
        END;
        THROW;
    END CATCH;

    SELECT CAST(SCOPE_IDENTITY() AS int) AS StockCountId;
END;
GO

CREATE OR ALTER PROCEDURE cnt.ListOpenCounts
AS
BEGIN
    SET NOCOUNT ON;

    SELECT c.StockCountId, c.LocationCode, COALESCE(l.[Name], N'') AS LocationName, c.StartedAt, c.StartedBy
    FROM cnt.StockCount AS c
    LEFT JOIN nav.[Location] AS l ON l.[Code] = c.LocationCode
    WHERE c.Status = 'Open'
    ORDER BY c.LocationCode;
END;
GO

-- Everything that can be on a shelf, with its bar codes, one row for each. The app keeps the list and can look up a
-- code when the server is out of reach. Blocked items are in it: they are not for sale, but they are there.
CREATE OR ALTER PROCEDURE cnt.ListItems
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        i.[No_] AS ItemNo,
        COALESCE(x.[Variant Code], N'') AS VariantCode,
        i.[Description] AS Description,
        COALESCE(x.[Cross-Reference No_], N'') AS BarCode
    FROM nav.[Item] AS i
    LEFT JOIN nav.[Item Cross Reference] AS x
        ON x.[Item No_] = i.[No_] AND x.[Cross-Reference Type] = 3 AND x.[Discontinue Bar Code] = 0
    WHERE i.[Type] = 0  -- goods, not services
    ORDER BY i.[No_], x.[Variant Code], x.[Cross-Reference No_];
END;
GO

-- What an app asks for every few seconds. It puts the two numbers on its next scans.
CREATE OR ALTER PROCEDURE cnt.GetState
    @StockCountId  int
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        c.Status,
        COALESCE((SELECT MAX([Entry No_]) FROM nav.[Item Ledger Entry]), 0) AS LedgerEntryNo,
        COALESCE((SELECT MAX(RecountNo) FROM cnt.Recount WHERE StockCountId = c.StockCountId), 0) AS RecountNo
    FROM cnt.StockCount AS c
    WHERE c.StockCountId = @StockCountId;
END;
GO

-- Items that were sent back, and whether they still wait for somebody to count them again. An app needs both: the first
-- to leave its own older scans out of what it shows, the second to say what there is to do.
CREATE OR ALTER PROCEDURE cnt.ListRecounts
    @StockCountId  int
AS
BEGIN
    SET NOCOUNT ON;

    WITH Asked AS
    (
        SELECT ItemNo, VariantCode, MAX(RecountNo) AS RecountNo
        FROM cnt.Recount
        WHERE StockCountId = @StockCountId
        GROUP BY ItemNo, VariantCode
    )
    SELECT
        a.ItemNo,
        a.VariantCode,
        COALESCE(i.[Description], N'') AS Description,
        a.RecountNo,
        CAST(
            CASE
                WHEN EXISTS
                    (
                        SELECT 1
                        FROM cnt.Scan AS s
                        WHERE
                            s.StockCountId = @StockCountId
                            AND s.ItemNo = a.ItemNo
                            AND s.VariantCode = a.VariantCode
                            AND s.RecountNo >= a.RecountNo
                    )
                    THEN 0
                ELSE 1
            END AS bit
        ) AS IsWaiting
    FROM Asked AS a
    LEFT JOIN nav.[Item] AS i ON i.[No_] = a.ItemNo
    ORDER BY a.ItemNo, a.VariantCode;
END;
GO

-- Stores scans and says for each whether it was taken. A scan that was sent before is taken again and stored once, so
-- an app that got no answer simply sends the same scans again. One bad scan does not hold up the others.
--
-- @Scans is JSON: [{"scanId": "6f1c...", "itemNo": "100001", "variantCode": "", "quantity": 2, "shelf": "A3",
-- "countedBy": "Олена", "scannedAt": "2026-12-24T18:02:11Z", "ledgerEntryNo": 451233, "recountNo": 0}, ...]
CREATE OR ALTER PROCEDURE cnt.RecordScans
    @StockCountId  int,
    @Scans         nvarchar(max)
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    IF @Scans IS NULL OR ISJSON(@Scans) = 0 OR LEFT(@Scans, 1) <> N'['
    BEGIN;
        THROW 57004, 'The scans have to be a JSON array.', 1;
    END;

    CREATE TABLE #Incoming
    (
        Position       int               NOT NULL PRIMARY KEY,
        SentId         nvarchar(100)     COLLATE DATABASE_DEFAULT NULL,
        ScanId         uniqueidentifier  NULL,
        ItemNo         nvarchar(100)     COLLATE DATABASE_DEFAULT NULL,
        VariantCode    nvarchar(100)     COLLATE DATABASE_DEFAULT NULL,
        Quantity       int               NULL,
        Shelf          nvarchar(100)     COLLATE DATABASE_DEFAULT NULL,
        CountedBy      nvarchar(100)     COLLATE DATABASE_DEFAULT NULL,
        ScannedAt      datetime2(0)      NULL,
        LedgerEntryNo  int               NULL,
        RecountNo      int               NULL,
        Outcome        varchar(20)       NOT NULL DEFAULT 'stored'
    );

    INSERT INTO #Incoming
    (
        Position, SentId, ScanId, ItemNo, VariantCode, Quantity, Shelf, CountedBy, ScannedAt, LedgerEntryNo, RecountNo
    )
    SELECT
        CAST(a.[key] AS int),
        j.ScanId,
        TRY_CAST(j.ScanId AS uniqueidentifier),
        j.ItemNo,
        COALESCE(j.VariantCode, N''),
        TRY_CAST(NULLIF(j.Quantity, N'') AS int),
        COALESCE(j.Shelf, N''),
        j.CountedBy,
        TRY_CONVERT(datetime2(0), NULLIF(j.ScannedAt, N''), 127),
        TRY_CAST(NULLIF(j.LedgerEntryNo, N'') AS int),
        TRY_CAST(NULLIF(j.RecountNo, N'') AS int)
    FROM OPENJSON(@Scans) AS a
    OUTER APPLY OPENJSON(IIF(a.[type] = 5, a.[value], N'{}')) WITH  -- 5 is an object
        (
            ScanId         nvarchar(100)  '$.scanId',
            ItemNo         nvarchar(100)  '$.itemNo',
            VariantCode    nvarchar(100)  '$.variantCode',
            Quantity       nvarchar(100)  '$.quantity',
            Shelf          nvarchar(100)  '$.shelf',
            CountedBy      nvarchar(100)  '$.countedBy',
            ScannedAt      nvarchar(100)  '$.scannedAt',
            LedgerEntryNo  nvarchar(100)  '$.ledgerEntryNo',
            RecountNo      nvarchar(100)  '$.recountNo'
        ) AS j;

    UPDATE s
    SET s.Outcome =
        CASE
            WHEN
                s.ScanId IS NULL OR s.ItemNo IS NULL OR s.Quantity IS NULL OR s.CountedBy IS NULL
                OR s.ScannedAt IS NULL OR s.LedgerEntryNo IS NULL OR s.RecountNo IS NULL
                OR s.CountedBy = N'' OR LEN(s.CountedBy) > 50 OR LEN(s.Shelf) > 20 OR LEN(s.VariantCode) > 10
                OR s.LedgerEntryNo < 0 OR s.RecountNo < 0
                THEN 'incomplete'
            WHEN s.Quantity NOT BETWEEN -9999 AND 9999 THEN 'quantity'
            WHEN i.[No_] IS NULL THEN 'unknown item'
            ELSE 'stored'
        END
    FROM #Incoming AS s
    LEFT JOIN nav.[Item] AS i ON i.[No_] = s.ItemNo;

    DECLARE @Status varchar(10), @LedgerEntryNo int, @RecountNo int;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- One app after the other for each count. Closing it waits for these scans, and later ones are turned away.
        SELECT @Status = Status FROM cnt.StockCount WITH (UPDLOCK) WHERE StockCountId = @StockCountId;
        IF @Status IS NULL OR @Status <> 'Open'
        BEGIN;
            THROW 57003, 'There is no such open count.', 1;
        END;

        SELECT @LedgerEntryNo = COALESCE(MAX([Entry No_]), 0) FROM nav.[Item Ledger Entry];
        SELECT @RecountNo = COALESCE(MAX(RecountNo), 0) FROM cnt.Recount WHERE StockCountId = @StockCountId;

        -- An app cannot know more than the server. If it seems to, the database was restored to an earlier moment.
        INSERT INTO cnt.Scan
        (
            StockCountId, ScanId, ItemNo, VariantCode, Quantity, Shelf, CountedBy, ScannedAt, LedgerEntryNo, RecountNo
        )
        SELECT
            @StockCountId,
            i.ScanId,
            i.ItemNo,
            i.VariantCode,
            i.Quantity,
            i.Shelf,
            i.CountedBy,
            i.ScannedAt,
            IIF(i.LedgerEntryNo > @LedgerEntryNo, @LedgerEntryNo, i.LedgerEntryNo),
            IIF(i.RecountNo > @RecountNo, @RecountNo, i.RecountNo)
        FROM #Incoming AS i
        WHERE
            i.Outcome = 'stored'
            -- Sent before, or twice in this batch
            AND NOT EXISTS (SELECT 1 FROM cnt.Scan AS s WHERE s.StockCountId = @StockCountId AND s.ScanId = i.ScanId)
            AND NOT EXISTS
                (
                    SELECT 1
                    FROM #Incoming AS e
                    WHERE e.ScanId = i.ScanId AND e.Outcome = 'stored' AND e.Position < i.Position
                )
        ORDER BY i.Position;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0
            ROLLBACK TRANSACTION;
        THROW;
    END CATCH;

    SELECT COALESCE(SentId, N'') AS ScanId, Outcome
    FROM #Incoming
    ORDER BY Position;
END;
GO

-- What a counter may do. The supervisor's right to the whole schema is in V010.
GRANT EXECUTE ON cnt.GetRights TO StockCounter;
GRANT EXECUTE ON cnt.ListOpenCounts TO StockCounter;
GRANT EXECUTE ON cnt.ListItems TO StockCounter;
GRANT EXECUTE ON cnt.GetState TO StockCounter;
GRANT EXECUTE ON cnt.ListRecounts TO StockCounter;
GRANT EXECUTE ON cnt.RecordScans TO StockCounter;
GO
