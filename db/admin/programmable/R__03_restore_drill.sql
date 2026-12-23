-- Proves that the backups can be used: restores a copy to a moment chosen on the spot, checks the copy and
-- drops it. How long it took and how it ended stays in dbo.RestoreDrill.
CREATE OR ALTER PROCEDURE dbo.RunRestoreDrill
    @DatabaseName  sysname
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @CopyName sysname = CONCAT(@DatabaseName, N'_drill');
    DECLARE @InDatabase nvarchar(300) = CONCAT(QUOTENAME(@DatabaseName), N'.sys.sp_executesql');
    DECLARE @InCopy nvarchar(300) = CONCAT(QUOTENAME(@CopyName), N'.sys.sp_executesql');
    DECLARE @DropCopy nvarchar(400) = CONCAT(N'DROP DATABASE IF EXISTS ', QUOTENAME(@CopyName));
    DECLARE @WriteMark nvarchar(200) =
        N'INSERT INTO ops.RestoreMark DEFAULT VALUES; SET @MarkId = SCOPE_IDENTITY();';
    DECLARE @DrillId int, @MarkBefore int, @MarkAfter int, @StopAt datetime, @Found nvarchar(20), @Files int;
    DECLARE @StartedAt datetime2(3), @RestoredAt datetime2(3), @Damage int;

    CREATE TABLE #Broken
    (
        Problem       varchar(40)     NOT NULL,
        LocationCode  nvarchar(10)    NOT NULL,
        ItemNo        nvarchar(20)    NOT NULL,
        Reference     nvarchar(40)    NOT NULL,
        Expected      decimal(19, 5)  NULL,
        Actual        decimal(19, 5)  NULL
    );

    INSERT INTO dbo.RestoreDrill (DatabaseName) VALUES (@DatabaseName);
    SET @DrillId = SCOPE_IDENTITY();

    BEGIN TRY
        -- Left behind if the server stopped during the last drill.
        EXEC sys.sp_executesql @DropCopy;

        -- This starts a chain if there is none yet, with a full backup that is of use from the next second on.
        EXEC dbo.BackupDatabase @DatabaseName = @DatabaseName, @Kind = 'log';
        WAITFOR DELAY '00:00:01.100';

        EXEC @InDatabase @WriteMark, N'@MarkId int OUTPUT', @MarkId = @MarkBefore OUTPUT;
        WAITFOR DELAY '00:00:00.100';
        SET @StopAt = SYSDATETIME();
        WAITFOR DELAY '00:00:00.100';
        EXEC @InDatabase @WriteMark, N'@MarkId int OUTPUT', @MarkId = @MarkAfter OUTPUT;
        EXEC dbo.BackupDatabase @DatabaseName = @DatabaseName, @Kind = 'log';

        SET @StartedAt = SYSDATETIME();
        EXEC dbo.RestoreCopy
            @DatabaseName = @DatabaseName, @CopyName = @CopyName, @StopAt = @StopAt, @BackupFiles = @Files OUTPUT;
        SET @RestoredAt = SYSDATETIME();
        UPDATE dbo.RestoreDrill
        SET
            StopAt = @StopAt,
            BackupFiles = @Files,
            RestoreSeconds = DATEDIFF(MILLISECOND, @StartedAt, @RestoredAt) / 1000.0
        WHERE RestoreDrillId = @DrillId;

        EXEC @InCopy
            N'SELECT @Found = STRING_AGG(CAST(RestoreMarkId AS nvarchar(10)), N'','') FROM ops.RestoreMark
            WHERE RestoreMarkId IN (@Before, @After);',
            N'@Before int, @After int, @Found nvarchar(20) OUTPUT',
            @Before = @MarkBefore, @After = @MarkAfter, @Found = @Found OUTPUT;
        IF COALESCE(@Found, N'') <> CAST(@MarkBefore AS nvarchar(10))
        BEGIN;
            THROW 55015, 'The copy is from another moment: it needs the first of the two marks and not the second.', 1;
        END;

        -- Reads every page of the copy, which also stands for the original's: the backup took them as they were.
        EXEC @Damage = @InCopy N'DBCC CHECKDB WITH NO_INFOMSGS;';
        IF @Damage <> 0
        BEGIN;
            THROW 55016, 'DBCC CHECKDB found damage in the copy. It is listed above.', 1;
        END;
        INSERT INTO #Broken
        EXEC @InCopy N'EXEC ops.CheckLedgers;';
        IF EXISTS (SELECT 1 FROM #Broken)
        BEGIN;
            SELECT Problem, LocationCode, ItemNo, Reference, Expected, Actual FROM #Broken;
            THROW 55017, 'The ledgers in the copy have broken entries. They are listed above.', 1;
        END;

        UPDATE dbo.RestoreDrill
        SET Outcome = 'Passed', CheckSeconds = DATEDIFF(MILLISECOND, @RestoredAt, SYSDATETIME()) / 1000.0
        WHERE RestoreDrillId = @DrillId;
        EXEC sys.sp_executesql @DropCopy;

        DECLARE @Moment nvarchar(23) = CONVERT(nvarchar(23), @StopAt, 121);
        RAISERROR (N'restore drill passed: %d backup files, to %s', 0, 1, @Files, @Moment);
    END TRY
    BEGIN CATCH
        UPDATE dbo.RestoreDrill SET Outcome = 'Failed', Problem = ERROR_MESSAGE() WHERE RestoreDrillId = @DrillId;
        EXEC sys.sp_executesql @DropCopy;
        THROW;
    END CATCH;
END;
GO
