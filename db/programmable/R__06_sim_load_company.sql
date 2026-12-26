-- First in, first out: what is on the shelf now came with the newest receipts. Those entries stay
-- open with the quantity that is left; everything older is used up.
CREATE OR ALTER PROCEDURE sim.SettleOpenEntries
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    WITH Receipt AS
    (
        SELECT
            e.[Entry No_],
            e.[Quantity],
            h.Quantity AS OnHand,
            COALESCE(
                SUM(e.[Quantity]) OVER
                (
                    PARTITION BY e.[Location Code], e.[Item No_], e.[Variant Code]
                    ORDER BY e.[Posting Date] DESC, e.[Entry No_] DESC
                    ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
                ), 0
            ) AS ReceivedLater
        FROM nav.[Item Ledger Entry] AS e
        INNER JOIN
            (
                SELECT [Location Code], [Item No_], [Variant Code], SUM([Quantity]) AS Quantity
                FROM nav.[Item Ledger Entry]
                GROUP BY [Location Code], [Item No_], [Variant Code]
                HAVING SUM([Quantity]) > 0
            ) AS h
            ON h.[Location Code] = e.[Location Code]
            AND h.[Item No_] = e.[Item No_]
            AND h.[Variant Code] = e.[Variant Code]
        WHERE e.[Positive] = 1
    )
    UPDATE e
    SET
        e.[Open] = 1,
        e.[Remaining Quantity] =
            CASE WHEN r.OnHand - r.ReceivedLater < r.[Quantity] THEN r.OnHand - r.ReceivedLater ELSE r.[Quantity] END
    FROM nav.[Item Ledger Entry] AS e
    INNER JOIN Receipt AS r ON r.[Entry No_] = e.[Entry No_]
    WHERE r.ReceivedLater < r.OnHand
    OPTION (MAXDOP 4);
END;
GO

-- Turns the ledgers' secondary indexes and SIFT totals off for a big load, and builds them again in
-- one pass afterwards, which costs far less than maintaining them entry by entry.
CREATE OR ALTER PROCEDURE sim.SetLedgerIndexes
    @Enabled  bit
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @Sql nvarchar(max);

    WITH Ledger AS
    (
        SELECT OBJECT_ID(base_object_name) AS object_id
        FROM sys.synonyms
        WHERE schema_id = SCHEMA_ID(N'nav') AND name IN (N'Item Ledger Entry', N'Value Entry')
    ),
    LedgerIndex AS
    (
        SELECT i.object_id, i.index_id, i.name
        FROM sys.indexes AS i
        INNER JOIN Ledger AS l ON l.object_id = i.object_id
        WHERE i.index_id > 1
        UNION ALL
        SELECT i.object_id, i.index_id, i.name
        FROM sys.indexes AS i
        INNER JOIN sys.views AS v ON v.object_id = i.object_id
        WHERE EXISTS
            (
                SELECT 1
                FROM sys.sql_expression_dependencies AS d
                INNER JOIN Ledger AS l ON l.object_id = d.referenced_id
                WHERE d.referencing_id = v.object_id
            )
    )
    SELECT @Sql = STRING_AGG(
        CAST(CONCAT(
            N'ALTER INDEX ', QUOTENAME(name), N' ON ',
            QUOTENAME(OBJECT_SCHEMA_NAME(object_id)), N'.', QUOTENAME(OBJECT_NAME(object_id)),
            CASE WHEN @Enabled = 1 THEN N' REBUILD WITH (MAXDOP = 4);' ELSE N' DISABLE;' END
        ) AS nvarchar(max)), N' ')
    FROM LedgerIndex;

    IF @Sql IS NULL
    BEGIN;
        THROW 53004, 'Found no ledger indexes. Does the nav schema still point at the company?', 1;
    END;

    EXEC sys.sp_executesql @Sql;
END;
GO

-- Builds the whole company. Each week is one transaction, so the log never holds more than a week.
CREATE OR ALTER PROCEDURE sim.LoadCompany
    @ScaleName   varchar(10) = 'small',
    @Seed        int = 1,
    @LastSunday  date = '20261220'
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @Weeks int = (SELECT Weeks FROM sim.Scale WHERE Name = @ScaleName);

    IF @Weeks IS NULL
    BEGIN;
        THROW 53001, 'Unknown scale. Use tiny, small or full.', 1;
    END;
    -- 1 January 1900 was a Monday, so this does not depend on the login's language.
    IF DATEDIFF(DAY, '19000101', @LastSunday) % 7 <> 6
    BEGIN;
        THROW 53002, 'The last day has to be a Sunday, because the simulation runs in whole weeks.', 1;
    END;
    IF EXISTS (SELECT 1 FROM sim.LoadedCompany) OR EXISTS (SELECT 1 FROM nav.[Item Ledger Entry])
    BEGIN;
        THROW 53003, 'The database already holds a company. Empty it first with: make reset', 1;
    END;

    -- Years of trade in a few minutes would only fill the log. Leaving the FULL model breaks the chain of log
    -- backups, so the next backup after the load is a full one. The statement is in a string because Flyway
    -- cannot run ALTER DATABASE in a transaction, and refuses a file that has both kinds.
    EXEC sys.sp_executesql N'ALTER DATABASE CURRENT SET RECOVERY SIMPLE;';

    INSERT INTO sim.LoadedCompany (ScaleName, Seed, FirstMonday, LastDate)
    VALUES (@ScaleName, @Seed, DATEADD(DAY, 1 - 7 * @Weeks, @LastSunday), @LastSunday);

    EXEC sim.CreateMasterData @ScaleName = @ScaleName, @Seed = @Seed;
    EXEC sim.CreatePriceLists;
    EXEC sim.CreateAccounts;
    EXEC sim.AddTaxData;
    EXEC sim.SetLedgerIndexes @Enabled = 0;

    DECLARE @WeekNo int = 0, @Posted int, @Entries int;
    WHILE @WeekNo < @Weeks
    BEGIN
        BEGIN TRANSACTION;
        EXEC sim.PostDeliveries @WeekNo = @WeekNo, @Arrive = 1;
        EXEC sim.PostSales @WeekNo = @WeekNo;
        EXEC sim.PostCostOfWeek @WeekNo = @WeekNo;
        COMMIT TRANSACTION;

        SET @WeekNo += 1;
        IF @WeekNo % 4 = 0 OR @WeekNo = @Weeks
        BEGIN
            SET @Entries = (SELECT MAX([Entry No_]) FROM nav.[Item Ledger Entry]);
            RAISERROR (N'week %d of %d, %d ledger entries', 0, 1, @WeekNo, @Weeks, @Entries) WITH NOWAIT;
        END;
    END;

    -- Next week's goods have left the warehouse, but have not reached the stores.
    BEGIN TRANSACTION;
    EXEC sim.PostDeliveries @WeekNo = @Weeks, @Arrive = 0;
    EXEC sim.PostCostOfWeek @WeekNo = @Weeks;
    COMMIT TRANSACTION;

    RAISERROR (N'settling open entries and building indexes', 0, 1) WITH NOWAIT;
    EXEC sim.SettleOpenEntries;
    EXEC sim.SetLedgerIndexes @Enabled = 1;

    UPDATE sim.LoadedCompany SET FinishedAt = SYSUTCDATETIME();
    EXEC sys.sp_executesql N'ALTER DATABASE CURRENT SET RECOVERY FULL;';
END;
GO
