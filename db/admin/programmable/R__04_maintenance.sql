-- The nightly care of a database. Statistics that are behind are brought up to date first, because a wrong idea of
-- the data makes a bad plan at once. Then indexes with half-empty pages are packed.
--
-- How full the pages are decides, and not how fragmented the index is. On an SSD the order of the pages hardly
-- matters, but half-empty ones take twice the memory, and memory is what this server has least of. REORGANIZE
-- works on every edition while others use the table, and can be stopped at any time without losing what is done.
CREATE OR ALTER PROCEDURE dbo.MaintainDatabase
    @DatabaseName        sysname,
    @ChangedPercent      int = 1,     -- update statistics when this share of the rows has changed
    @FullPercent         int = 75,    -- pack an index whose pages are less full than this
    @SmallestIndexPages  int = 1000,  -- 8 MB; packing anything smaller gains nothing
    @MinutesLimit        int = 30     -- starts nothing new after this time
AS
BEGIN
    SET NOCOUNT ON;
    -- Posting comes first. A table that is busy for more than five seconds has to wait for the next night.
    SET LOCK_TIMEOUT 5000;

    IF DB_ID(@DatabaseName) IS NULL
    BEGIN;
        THROW 55021, 'There is no database of that name.', 1;
    END;

    DECLARE @Deadline datetime2(7) = DATEADD(MINUTE, @MinutesLimit, SYSDATETIME());
    DECLARE @InDatabase nvarchar(300) = CONCAT(QUOTENAME(@DatabaseName), N'.sys.sp_executesql');

    CREATE TABLE #Work
    (
        WorkId       int             IDENTITY (1, 1) NOT NULL PRIMARY KEY,
        Statement    nvarchar(1000)  COLLATE DATABASE_DEFAULT NOT NULL,
        Reason       nvarchar(200)   COLLATE DATABASE_DEFAULT NULL,
        ObjectId     int             NULL,  -- for an index: how full its pages are is measured when its turn comes
        IndexId      int             NULL,
        FullPercent  int             NULL
    );

    -- RESAMPLE keeps the share of rows that was read last time: a full scan stays a full scan.
    EXEC @InDatabase N'
        INSERT INTO #Work (Statement, Reason)
        SELECT
            CONCAT(
                N''UPDATE STATISTICS '', QUOTENAME(OBJECT_SCHEMA_NAME(s.object_id)), N''.'',
                QUOTENAME(OBJECT_NAME(s.object_id)), N'' '', QUOTENAME(s.name), N'' WITH RESAMPLE;''
            ),
            CONCAT(p.modification_counter, N'' changes since '', p.rows, N'' rows'')
        FROM sys.stats AS s
        INNER JOIN sys.objects AS o ON o.object_id = s.object_id AND o.is_ms_shipped = 0
        CROSS APPLY sys.dm_db_stats_properties(s.object_id, s.stats_id) AS p
        WHERE p.modification_counter > 0 AND p.modification_counter >= p.rows * @ChangedPercent / 100.0
        ORDER BY p.modification_counter DESC;',
        N'@ChangedPercent int',
        @ChangedPercent = @ChangedPercent;

    EXEC @InDatabase N'
        INSERT INTO #Work (Statement, ObjectId, IndexId, FullPercent)
        SELECT
            CONCAT(
                N''ALTER INDEX '', QUOTENAME(i.name), N'' ON '', QUOTENAME(OBJECT_SCHEMA_NAME(i.object_id)), N''.'',
                QUOTENAME(OBJECT_NAME(i.object_id)), N'' REORGANIZE;''
            ),
            i.object_id,
            i.index_id,
            @FullPercent * COALESCE(NULLIF(i.fill_factor, 0), 100) / 100
        FROM sys.indexes AS i
        INNER JOIN sys.objects AS o ON o.object_id = i.object_id AND o.is_ms_shipped = 0
        CROSS APPLY
            (
                SELECT SUM(p.in_row_used_page_count) AS Pages
                FROM sys.dm_db_partition_stats AS p
                WHERE p.object_id = i.object_id AND p.index_id = i.index_id
            ) AS size
        WHERE i.type IN (1, 2) AND i.is_disabled = 0 AND size.Pages >= @SmallestIndexPages
        ORDER BY size.Pages DESC;',
        N'@FullPercent int, @SmallestIndexPages int',
        @FullPercent = @FullPercent, @SmallestIndexPages = @SmallestIndexPages;

    DECLARE @WorkId int = 0, @Statement nvarchar(1000), @Reason nvarchar(200), @Problem nvarchar(2048);
    DECLARE @ObjectId int, @IndexId int, @Limit int, @Full float, @StartedAt datetime2(3);
    DECLARE @Done int = 0, @Busy int = 0, @Failed int = 0;
    WHILE SYSDATETIME() < @Deadline
    BEGIN
        SELECT TOP (1)
            @WorkId = WorkId, @Statement = Statement, @Reason = Reason, @ObjectId = ObjectId, @IndexId = IndexId,
            @Limit = FullPercent, @Problem = NULL, @StartedAt = SYSDATETIME()
        FROM #Work
        WHERE WorkId > @WorkId
        ORDER BY WorkId;
        IF @@ROWCOUNT = 0
            BREAK;

        BEGIN TRY
            IF @IndexId IS NOT NULL
            BEGIN
                SELECT @Full = MIN(avg_page_space_used_in_percent)
                FROM sys.dm_db_index_physical_stats(DB_ID(@DatabaseName), @ObjectId, @IndexId, NULL, 'SAMPLED')
                WHERE index_level = 0 AND alloc_unit_type_desc = 'IN_ROW_DATA';
                IF @Full >= @Limit
                    CONTINUE;
                SET @Reason = CONCAT(N'pages ', CAST(@Full AS int), N'% full');
            END;
            EXEC @InDatabase @Statement;
            SET @Done += 1;
        END TRY
        BEGIN CATCH
            SET @Problem = ERROR_MESSAGE();
            IF ERROR_NUMBER() = 1222  -- lock timeout
                SET @Busy += 1;
            ELSE
                SET @Failed += 1;
        END CATCH;
        INSERT INTO dbo.MaintenanceStep (DatabaseName, StartedAt, Seconds, Statement, Reason, Problem)
        VALUES
            (
                @DatabaseName, @StartedAt, DATEDIFF(MILLISECOND, @StartedAt, SYSDATETIME()) / 1000.0, @Statement,
                COALESCE(@Reason, N'not measured'), @Problem
            );
    END;

    DELETE FROM dbo.MaintenanceStep WHERE StartedAt < DATEADD(DAY, -90, SYSDATETIME());

    RAISERROR (N'maintenance: %d steps done, %d put off for a busy table, %d failed', 0, 1, @Done, @Busy, @Failed);
    IF @Failed > 0
    BEGIN;
        THROW 55022, 'Some steps failed. dbo.MaintenanceStep has their errors.', 1;
    END;
END;
GO
