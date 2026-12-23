-- Navision leaves integrity to its own code, so an import, a restore gone wrong or a hand-written
-- UPDATE can break the ledgers without an error. This lists what is broken; no rows means all is well.
CREATE OR ALTER PROCEDURE ops.CheckLedgers
    @FailOnFinding  bit = 0  -- 1 raises an error after the list, for jobs and scripts
AS
BEGIN
    SET NOCOUNT ON;

    CREATE TABLE #Finding
    (
        Problem       varchar(40)     NOT NULL,
        LocationCode  nvarchar(10)    COLLATE DATABASE_DEFAULT NOT NULL,
        ItemNo        nvarchar(20)    COLLATE DATABASE_DEFAULT NOT NULL,
        Reference     nvarchar(40)    COLLATE DATABASE_DEFAULT NOT NULL,
        Expected      decimal(19, 5)  NULL,
        Actual        decimal(19, 5)  NULL
    );

    -- Stock may never go below zero at the end of any day.
    WITH DayMovement AS
    (
        SELECT [Location Code], [Item No_], [Variant Code], [Posting Date], SUM([Quantity]) AS Quantity
        FROM nav.[Item Ledger Entry]
        GROUP BY [Location Code], [Item No_], [Variant Code], [Posting Date]
    ),
    Balance AS
    (
        SELECT
            [Location Code],
            [Item No_],
            [Posting Date],
            SUM(Quantity) OVER
            (
                PARTITION BY [Location Code], [Item No_], [Variant Code]
                ORDER BY [Posting Date] ROWS UNBOUNDED PRECEDING
            ) AS Quantity
        FROM DayMovement
    )
    INSERT INTO #Finding (Problem, LocationCode, ItemNo, Reference, Expected, Actual)
    SELECT 'negative stock', [Location Code], [Item No_], CONVERT(char(10), MIN([Posting Date]), 23), 0, MIN(Quantity)
    FROM Balance
    WHERE Quantity < 0
    GROUP BY [Location Code], [Item No_]
    -- One core, unlike the checks below: run in parallel, this statement warns about NULLs that are not there.
    OPTION (MAXDOP 1);

    -- What the open entries say is left has to be what is in stock.
    INSERT INTO #Finding (Problem, LocationCode, ItemNo, Reference, Expected, Actual)
    SELECT 'remaining quantity', [Location Code], [Item No_], N'', SUM([Quantity]), SUM([Remaining Quantity])
    FROM nav.[Item Ledger Entry]
    GROUP BY [Location Code], [Item No_], [Variant Code]
    HAVING SUM([Quantity]) <> SUM([Remaining Quantity])
    OPTION (MAXDOP 4);

    -- Every item ledger entry has its quantity in the value entries.
    INSERT INTO #Finding (Problem, LocationCode, ItemNo, Reference, Expected, Actual)
    SELECT
        'quantity without value entry', e.[Location Code], e.[Item No_], CAST(e.[Entry No_] AS nvarchar(40)),
        e.[Quantity], COALESCE(v.Quantity, 0)
    FROM nav.[Item Ledger Entry] AS e
    LEFT JOIN
        (
            SELECT [Item Ledger Entry No_], SUM([Item Ledger Entry Quantity]) AS Quantity
            FROM nav.[Value Entry]
            GROUP BY [Item Ledger Entry No_]
        ) AS v ON v.[Item Ledger Entry No_] = e.[Entry No_]
    WHERE e.[Quantity] <> COALESCE(v.Quantity, 0)
    OPTION (MAXDOP 4);

    -- And the other way round: every value entry belongs to an item ledger entry for the same goods in the same
    -- place. The reports add up the value entries, so they would count goods and money that no ledger entry has.
    INSERT INTO #Finding (Problem, LocationCode, ItemNo, Reference, Expected, Actual)
    SELECT
        'value entry without ledger entry', v.[Location Code], v.[Item No_], CAST(v.[Entry No_] AS nvarchar(40)),
        0, v.[Cost Amount (Actual)]
    FROM nav.[Value Entry] AS v
    WHERE NOT EXISTS
        (
            SELECT 1
            FROM nav.[Item Ledger Entry] AS e
            WHERE
                e.[Entry No_] = v.[Item Ledger Entry No_]
                AND e.[Item No_] = v.[Item No_]
                AND e.[Variant Code] = v.[Variant Code]
                AND e.[Location Code] = v.[Location Code]
        )
    OPTION (MAXDOP 4);

    -- Nothing in stock is worth nothing.
    INSERT INTO #Finding (Problem, LocationCode, ItemNo, Reference, Expected, Actual)
    SELECT 'value without stock', [Location Code], [Item No_], N'', 0, SUM([Cost Amount (Actual)])
    FROM nav.[Value Entry]
    GROUP BY [Location Code], [Item No_], [Variant Code]
    HAVING SUM([Item Ledger Entry Quantity]) = 0 AND SUM([Cost Amount (Actual)]) <> 0
    OPTION (MAXDOP 4);

    -- A transfer moves goods; it neither makes nor loses them.
    INSERT INTO #Finding (Problem, LocationCode, ItemNo, Reference, Expected, Actual)
    SELECT
        'transfer out of balance', N'', [Item No_], CONCAT([Document No_], N'/', [Document Line No_]),
        0, SUM([Quantity])
    FROM nav.[Item Ledger Entry]
    WHERE [Entry Type] = 4
    GROUP BY [Document No_], [Document Line No_], [Item No_]
    HAVING SUM([Quantity]) <> 0
    OPTION (MAXDOP 4);

    -- Entries for an item or a location that does not exist, which reports with an inner join lose.
    INSERT INTO #Finding (Problem, LocationCode, ItemNo, Reference, Expected, Actual)
    SELECT
        'unknown item or location', e.[Location Code], e.[Item No_], CAST(MIN(e.[Entry No_]) AS nvarchar(40)),
        NULL, NULL
    FROM nav.[Item Ledger Entry] AS e
    LEFT JOIN nav.[Item] AS i ON i.[No_] = e.[Item No_]
    LEFT JOIN nav.[Location] AS l ON l.[Code] = e.[Location Code]
    WHERE i.[No_] IS NULL OR l.[Code] IS NULL
    GROUP BY e.[Location Code], e.[Item No_]
    OPTION (MAXDOP 4);

    SELECT Problem, LocationCode, ItemNo, Reference, Expected, Actual
    FROM #Finding
    ORDER BY Problem, LocationCode, ItemNo, Reference;

    IF @FailOnFinding = 1 AND EXISTS (SELECT 1 FROM #Finding)
    BEGIN;
        THROW 54001, 'The ledgers have broken entries. They are listed above.', 1;
    END;
END;
GO
