-- Restores a database under another name, as it was at one moment, next to the original. What to restore is read
-- from the backup files and not from msdb: on the day it matters, msdb may be gone with the server.
CREATE OR ALTER PROCEDURE dbo.RestoreCopy
    @DatabaseName  sysname,              -- whose backups to use
    @CopyName      sysname,              -- the database to create
    @StopAt        datetime = NULL,      -- in the server's time; without it, everything the backups hold
    @KeepFreeMb    int = 1024,           -- of the disk, for everybody else
    @BackupFiles   int = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;

    IF DB_ID(@CopyName) IS NOT NULL
    BEGIN;
        THROW 55011, 'There is a database with the name of the copy already. Drop it or choose another name.', 1;
    END;

    -- What RESTORE HEADERONLY returns in SQL Server 2022. INSERT ... EXEC wants every column, in this order.
    CREATE TABLE #Header
    (
        BackupName nvarchar(128), BackupDescription nvarchar(255), BackupType smallint, ExpirationDate datetime,
        Compressed bit, Position smallint, DeviceType tinyint, UserName nvarchar(128), ServerName nvarchar(128),
        DatabaseName nvarchar(128), DatabaseVersion int, DatabaseCreationDate datetime, BackupSize numeric(20, 0),
        FirstLSN numeric(25, 0), LastLSN numeric(25, 0), CheckpointLSN numeric(25, 0),
        DatabaseBackupLSN numeric(25, 0), BackupStartDate datetime, BackupFinishDate datetime, SortOrder smallint,
        CodePage smallint, UnicodeLocaleId int, UnicodeComparisonStyle int, CompatibilityLevel tinyint,
        SoftwareVendorId int, SoftwareVersionMajor int, SoftwareVersionMinor int, SoftwareVersionBuild int,
        MachineName nvarchar(128), Flags int, BindingID uniqueidentifier, RecoveryForkID uniqueidentifier,
        Collation nvarchar(128), FamilyGUID uniqueidentifier, HasBulkLoggedData bit, IsSnapshot bit, IsReadOnly bit,
        IsSingleUser bit, HasBackupChecksums bit, IsDamaged bit, BeginsLogChain bit, HasIncompleteMetaData bit,
        IsForceOffline bit, IsCopyOnly bit, FirstRecoveryForkID uniqueidentifier, ForkPointLSN numeric(25, 0),
        RecoveryModel nvarchar(60), DifferentialBaseLSN numeric(25, 0), DifferentialBaseGUID uniqueidentifier,
        BackupTypeDescription nvarchar(60), BackupSetGUID uniqueidentifier, CompressedBackupSize bigint,
        Containment tinyint, KeyAlgorithm nvarchar(32), EncryptorThumbprint varbinary(20), EncryptorType nvarchar(32),
        LastValidRestoreTime datetime, TimeZone nvarchar(32), CompressionAlgorithm nvarchar(32)
    );
    CREATE TABLE #Backup
    (
        BackupFile          nvarchar(260)     NOT NULL,
        BackupType          int               NOT NULL,  -- 1 full, 2 log, 5 differential
        StartedAt           datetime          NOT NULL,
        FinishedBy          datetime          NOT NULL,
        FirstLsn            numeric(25, 0)    NOT NULL,
        LastLsn             numeric(25, 0)    NOT NULL,
        ForkId              uniqueidentifier  NOT NULL,
        BackupSetId         uniqueidentifier  NOT NULL,
        DifferentialBaseId  uniqueidentifier  NULL
    );
    CREATE TABLE #Step
    (
        StepNo      int             IDENTITY (1, 1) NOT NULL,
        BackupFile  nvarchar(260)   NOT NULL,
        BackupType  int             NOT NULL,
        LastLsn     numeric(25, 0)  NOT NULL
    );

    DECLARE @File nvarchar(260), @Message nvarchar(2048);
    DECLARE FileList CURSOR LOCAL FAST_FORWARD FOR
        SELECT full_filesystem_path
        FROM sys.dm_os_enumerate_filesystem(CONCAT(N'/backup/', @DatabaseName), N'*_*')
        WHERE is_directory = 0;
    OPEN FileList;
    FETCH NEXT FROM FileList INTO @File;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        TRUNCATE TABLE #Header;
        BEGIN TRY
            INSERT INTO #Header
            EXEC sys.sp_executesql N'RESTORE HEADERONLY FROM DISK = @File', N'@File nvarchar(260)', @File = @File;
        END TRY
        BEGIN CATCH
            -- A power cut can leave half a backup behind. If the restore needs it, the chain ends before it, and
            -- that is noticed below.
            RAISERROR (N'passed over, not a readable backup: %s', 0, 1, @File) WITH NOWAIT;
        END CATCH;

        -- The header's own times have whole seconds only. dbo.BackupDatabase leaves the exact start in the
        -- description, and a second more than the finish is safe.
        INSERT INTO #Backup
        SELECT
            @File, BackupType, COALESCE(TRY_CONVERT(datetime, BackupDescription, 121), BackupStartDate),
            DATEADD(SECOND, 1, BackupFinishDate), FirstLSN, LastLSN, RecoveryForkID, BackupSetGUID,
            DifferentialBaseGUID
        FROM #Header
        WHERE BackupFinishDate IS NOT NULL;
        FETCH NEXT FROM FileList INTO @File;
    END;

    -- First the last full backup before the moment, then the last differential that was made on top of it.
    DECLARE @Until datetime = COALESCE(@StopAt, '99991231');
    DECLARE @BaseId uniqueidentifier, @ForkId uniqueidentifier, @Lsn numeric(25, 0), @LogStartedAt datetime;

    SELECT TOP (1)
        @File = BackupFile, @BaseId = BackupSetId, @ForkId = ForkId, @Lsn = LastLsn
    FROM #Backup
    WHERE BackupType = 1 AND FinishedBy <= @Until
    ORDER BY StartedAt DESC;
    IF @@ROWCOUNT = 0
    BEGIN;
        SET @Message = CONCAT(N'/backup/', @DatabaseName, N' has no full backup from before that moment.');
        THROW 55012, @Message, 1;
    END;
    INSERT INTO #Step (BackupFile, BackupType, LastLsn) VALUES (@File, 1, @Lsn);

    SELECT TOP (1) @File = BackupFile, @Lsn = LastLsn
    FROM #Backup
    WHERE BackupType = 5 AND DifferentialBaseId = @BaseId AND FinishedBy <= @Until
    ORDER BY StartedAt DESC;
    IF @@ROWCOUNT = 1
        INSERT INTO #Step (BackupFile, BackupType, LastLsn) VALUES (@File, 5, @Lsn);

    -- Then every log backup that goes on where the one before it ended, up to the one that was started after the
    -- moment. A database that was once restored in place has two histories from that point on, called forks, with
    -- the same log sequence numbers; the log has to come from the fork of the full backup.
    WHILE 1 = 1
    BEGIN
        SELECT TOP (1) @File = BackupFile, @Lsn = LastLsn, @LogStartedAt = StartedAt
        FROM #Backup
        WHERE BackupType = 2 AND ForkId = @ForkId AND FirstLsn <= @Lsn AND LastLsn > @Lsn
        ORDER BY StartedAt;
        IF @@ROWCOUNT = 0
            BREAK;
        INSERT INTO #Step (BackupFile, BackupType, LastLsn) VALUES (@File, 2, @Lsn);
        IF @LogStartedAt >= @Until
            BREAK;
    END;

    IF @StopAt IS NOT NULL AND (@LogStartedAt IS NULL OR @LogStartedAt < @StopAt)
    BEGIN;
        SET @Message = CONCAT(
            N'The chain of backups ends before that moment, with ', @File,
            N'. The next log backup was not taken yet, or it is missing.',
            N' The last moment that is covered: ' + CONVERT(nvarchar(23), @LogStartedAt, 121)
        );
        THROW 55013, @Message, 1;
    END;

    -- The files of the copy go next to the original's, under names of their own.
    SELECT TOP (1) @File = BackupFile FROM #Step WHERE StepNo = 1;
    CREATE TABLE #File
    (
        LogicalName nvarchar(128), PhysicalName nvarchar(260), Type char(1), FileGroupName nvarchar(128),
        Size numeric(20, 0), MaxSize numeric(20, 0), FileId bigint, CreateLSN numeric(25, 0), DropLSN numeric(25, 0),
        UniqueId uniqueidentifier, ReadOnlyLSN numeric(25, 0), ReadWriteLSN numeric(25, 0), BackupSizeInBytes bigint,
        SourceBlockSize int, FileGroupId int, LogGroupGUID uniqueidentifier, DifferentialBaseLSN numeric(25, 0),
        DifferentialBaseGUID uniqueidentifier, IsReadOnly bit, IsPresent bit, TDEThumbprint varbinary(32),
        SnapshotUrl nvarchar(360)
    );
    INSERT INTO #File
    EXEC sys.sp_executesql N'RESTORE FILELISTONLY FROM DISK = @File', N'@File nvarchar(260)', @File = @File;

    -- RESTORE would write until the disk is full, fail, and take every other program on it along.
    DECLARE @NeededMb bigint = (SELECT SUM(Size) / 1048576 FROM #File);
    DECLARE @FreeMb bigint =
        (SELECT available_bytes / 1048576 FROM sys.dm_os_volume_stats(DB_ID(N'master'), 1));
    IF @FreeMb - @KeepFreeMb < @NeededMb
    BEGIN;
        SET @Message = CONCAT(
            N'The copy takes ', @NeededMb, N' MB, and ', @KeepFreeMb, N' MB of the disk have to stay free. It has ',
            @FreeMb, N' MB left.'
        );
        THROW 55014, @Message, 1;
    END;

    CREATE TABLE #Target
    (
        LogicalName  nvarchar(128)  NOT NULL,
        Path         nvarchar(260)  COLLATE DATABASE_DEFAULT NOT NULL,
        WasThere     bit            NOT NULL  -- a database somebody detached to keep, for example
    );
    INSERT INTO #Target (LogicalName, Path, WasThere)
    SELECT f.LogicalName, p.Path, e.file_exists
    FROM #File AS f
    CROSS APPLY
        (
            SELECT CONCAT(
                CAST(SERVERPROPERTY('InstanceDefaultDataPath') AS nvarchar(200)), @CopyName, N'_', f.FileId,
                IIF(f.Type = 'L', N'.ldf', N'.mdf')
            ) AS Path
        ) AS p
    CROSS APPLY sys.dm_os_file_exists(p.Path) AS e;
    DECLARE @Moves nvarchar(max) =
        (
            SELECT STRING_AGG(CAST(CONCAT(
                N', MOVE N', QUOTENAME(LogicalName, ''''), N' TO N', QUOTENAME(Path, '''')
            ) AS nvarchar(max)), N'')
            FROM #Target
        );

    DECLARE @StepNo int = 1, @Type int, @Sql nvarchar(max);
    SET @BackupFiles = (SELECT COUNT(*) FROM #Step);
    BEGIN TRY
        WHILE @StepNo <= @BackupFiles
        BEGIN
            SELECT @File = BackupFile, @Type = BackupType, @Lsn = LastLsn FROM #Step WHERE StepNo = @StepNo;
            SET @Sql = CASE @Type
                WHEN 1 THEN N'RESTORE DATABASE @CopyName FROM DISK = @File WITH NORECOVERY, CHECKSUM' + @Moves
                WHEN 5 THEN N'RESTORE DATABASE @CopyName FROM DISK = @File WITH NORECOVERY, CHECKSUM'
                ELSE N'RESTORE LOG @CopyName FROM DISK = @File WITH NORECOVERY, CHECKSUM'
                    + IIF(@StopAt IS NOT NULL, N', STOPAT = @StopAt', N'')
            END;
            EXEC sys.sp_executesql
                @Sql,
                N'@CopyName sysname, @File nvarchar(260), @StopAt datetime',
                @CopyName = @CopyName, @File = @File, @StopAt = @StopAt;
            -- A log that was started before the moment can reach beyond it, because a backup may have to wait for its
            -- turn while others commit. STOPAT cuts it off there, and the logs after it no longer fit.
            IF @Type = 2
                AND EXISTS
                (
                    SELECT 1 FROM sys.master_files WHERE database_id = DB_ID(@CopyName) AND redo_start_lsn < @Lsn
                )
                SET @BackupFiles = @StepNo;
            SET @StepNo += 1;
        END;
        RESTORE DATABASE @CopyName WITH RECOVERY;
    END TRY
    BEGIN CATCH
        RAISERROR (N'could not restore %s', 0, 1, @File) WITH NOWAIT;
        SET @Sql = CONCAT(N'DROP DATABASE IF EXISTS ', QUOTENAME(@CopyName));
        EXEC sys.sp_executesql @Sql;
        -- That leaves files behind which RESTORE had no room to finish, and the disk would stay full. All others
        -- are gone after a moment.
        WAITFOR DELAY '00:00:01';
        SELECT @Sql = STRING_AGG(CONCAT(N'EXEC master.sys.xp_delete_files N', QUOTENAME(t.Path, ''''), N';'), N' ')
        FROM #Target AS t
        CROSS APPLY sys.dm_os_file_exists(t.Path) AS e
        WHERE
            t.WasThere = 0
            AND e.file_exists = 1
            AND NOT EXISTS (SELECT 1 FROM sys.master_files AS f WHERE f.physical_name = t.Path);
        IF @Sql IS NOT NULL
            EXEC sys.sp_executesql @Sql;
        -- RESTORE raises an error with the reason, such as a full disk, and then "terminating abnormally".
        -- ERROR_MESSAGE() has only the second. This passes on both.
        THROW;
    END CATCH;
END;
GO
