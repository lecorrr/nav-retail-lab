-- Backs a database up to /backup and reads the file back. Without a kind it takes the one that is due, by the
-- age of the last backup and not by the clock: a lab is off at night, and SQL Server Agent skips what it missed.
CREATE OR ALTER PROCEDURE dbo.BackupDatabase
    @DatabaseName       sysname,
    @Kind               varchar(12) = NULL,  -- full, differential or log
    @FullDays           int = 7,
    @DifferentialHours  int = 24,
    @KeepDays           int = 14  -- a restore to any moment of these days stays possible
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    IF @Kind NOT IN ('full', 'differential', 'log')
    BEGIN;
        THROW 55001, 'A backup is full, differential or log. Without a kind the one that is due is taken.', 1;
    END;
    IF NOT EXISTS (SELECT 1 FROM sys.databases WHERE name = @DatabaseName AND state = 0 AND recovery_model = 1)
    BEGIN;
        THROW 55002, 'No database of that name is online with its recovery model set to FULL.', 1;
    END;

    -- What the next backup can build on: full and differential backups of this very database that are still on
    -- disk. A database that was created again or restored is on a new recovery fork and starts over. So does one
    -- whose log was cut by a spell in the SIMPLE model, which leaves last_log_backup_lsn empty.
    CREATE TABLE #Base
    (
        Type        char(1)   NOT NULL,
        FinishedAt  datetime  NOT NULL
    );
    INSERT INTO #Base (Type, FinishedAt)
    SELECT b.type, b.backup_finish_date
    FROM sys.database_recovery_status AS r
    INNER JOIN msdb.dbo.backupset AS b ON b.last_recovery_fork_guid = r.recovery_fork_guid
    INNER JOIN msdb.dbo.backupmediafamily AS f ON f.media_set_id = b.media_set_id
    CROSS APPLY sys.dm_os_file_exists(f.physical_device_name) AS e
    WHERE
        r.database_id = DB_ID(@DatabaseName)
        AND r.last_log_backup_lsn IS NOT NULL
        AND b.type IN ('D', 'I')
        AND b.is_copy_only = 0
        AND e.file_exists = 1;

    DECLARE @Now datetime2(7) = SYSDATETIME();
    DECLARE @LastFull datetime = (SELECT MAX(FinishedAt) FROM #Base WHERE Type = 'D');
    DECLARE @LastBase datetime = (SELECT MAX(FinishedAt) FROM #Base);

    SET @Kind = CASE
        WHEN @LastFull IS NULL THEN 'full'
        WHEN @Kind IS NOT NULL THEN @Kind
        WHEN @LastFull < DATEADD(DAY, -@FullDays, @Now) THEN 'full'
        WHEN @LastBase < DATEADD(HOUR, -@DifferentialHours, @Now) THEN 'differential'
        ELSE 'log'
    END;

    -- The time comes first in the name, so names sort by age. The session's number keeps apart what the backup job
    -- and the restore drill start in the same moment: SQL Server's clock on Linux moves in steps of 4 milliseconds.
    DECLARE @Folder nvarchar(260) = CONCAT(N'/backup/', @DatabaseName);
    DECLARE @FileName nvarchar(260) = CONCAT(
        FORMAT(@Now, 'yyyyMMdd_HHmmss_fff'), N'_', @@SPID, N'_', @Kind, IIF(@Kind = 'log', N'.trn', N'.bak')
    );
    DECLARE @File nvarchar(260) = CONCAT(@Folder, N'/', @FileName);
    -- A backup's own start time has whole seconds only, too coarse for a restore to a moment. The description
    -- has it to the millisecond: whatever was committed by then is in this backup.
    DECLARE @StartedAt nvarchar(23) = CONVERT(nvarchar(23), @Now, 121);

    IF @Kind = 'full'
        BACKUP DATABASE @DatabaseName TO DISK = @File WITH DESCRIPTION = @StartedAt, COMPRESSION, CHECKSUM;
    IF @Kind = 'differential'
        BACKUP DATABASE @DatabaseName TO DISK = @File
        WITH DIFFERENTIAL, DESCRIPTION = @StartedAt, COMPRESSION, CHECKSUM;
    IF @Kind = 'log'
        BACKUP LOG @DatabaseName TO DISK = @File WITH DESCRIPTION = @StartedAt, COMPRESSION, CHECKSUM;

    -- In a string because sqlfluff cannot read this statement, and would then check nothing in this file.
    EXEC sys.sp_executesql
        N'RESTORE VERIFYONLY FROM DISK = @File WITH CHECKSUM;', N'@File nvarchar(260)', @File = @File;

    -- A restore to the first of the days to keep starts from the last full backup before it. Everything older
    -- than that one can go.
    DECLARE @FirstToKeep nvarchar(260) =
        (
            SELECT MAX(file_or_directory_name)
            FROM sys.dm_os_enumerate_filesystem(@Folder, N'*_full.bak')
            WHERE file_or_directory_name < FORMAT(DATEADD(DAY, -@KeepDays, @Now), 'yyyyMMdd_HHmmss_fff')
        );
    DECLARE @Expired nvarchar(260) = N'';
    WHILE 1 = 1
    BEGIN
        SET @Expired =
            (
                SELECT MIN(full_filesystem_path)
                FROM sys.dm_os_enumerate_filesystem(@Folder, N'*_*')
                WHERE file_or_directory_name < @FirstToKeep AND full_filesystem_path > @Expired
            );
        IF @Expired IS NULL
            BREAK;
        EXEC master.sys.xp_delete_files @Expired;
    END;

    -- A message and not a result: this is what shows up in the job's history.
    RAISERROR (N'%s backup: %s', 0, 1, @Kind, @File) WITH NOWAIT;
END;
GO
