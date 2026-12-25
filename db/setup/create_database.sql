-- Creates the database if it is not there and brings its settings up to date. Safe to repeat.
-- sqlcmd fills in the name: make up passes nav_lab, make test passes nav_lab_test.

-- Case-sensitive, as Navision creates its databases, with Ukrainian sorting.
IF DB_ID(N'$(DatabaseName)') IS NULL
    CREATE DATABASE [$(DatabaseName)] COLLATE Ukrainian_100_CS_AS;
GO

-- SQL Server 2017's behaviour: Microsoft confirmed that version for Navision 2015 to 2018, and code
-- that needs a newer one would not run on a server that old.
ALTER DATABASE [$(DatabaseName)] SET COMPATIBILITY_LEVEL = 140;

-- Reports read the last committed version of a row and neither block posting nor wait for it.
IF (SELECT is_read_committed_snapshot_on FROM sys.databases WHERE name = N'$(DatabaseName)') = 0
    ALTER DATABASE [$(DatabaseName)] SET READ_COMMITTED_SNAPSHOT ON WITH ROLLBACK IMMEDIATE;

-- Lets a program read several reports as of one moment, as the monthly report does.
IF (SELECT snapshot_isolation_state FROM sys.databases WHERE name = N'$(DatabaseName)') = 0
    ALTER DATABASE [$(DatabaseName)] SET ALLOW_SNAPSHOT_ISOLATION ON;

-- Keeps the log until it is backed up, so the database can be restored to any moment. The first full backup
-- starts that; until then SQL Server empties the log by itself.
ALTER DATABASE [$(DatabaseName)] SET RECOVERY FULL;

-- Steps big enough that a load of several gigabytes does not stop to grow hundreds of times.
ALTER DATABASE [$(DatabaseName)] MODIFY FILE (NAME = [$(DatabaseName)], FILEGROWTH = 512MB);
ALTER DATABASE [$(DatabaseName)] MODIFY FILE (NAME = [$(DatabaseName)_log], FILEGROWTH = 256MB);

ALTER DATABASE [$(DatabaseName)] SET QUERY_STORE = ON
    (OPERATION_MODE = READ_WRITE, QUERY_CAPTURE_MODE = AUTO, MAX_STORAGE_SIZE_MB = 512);
GO

USE [$(DatabaseName)];
GO

-- Microsoft's advice for Navision: its many short queries gain nothing from parallel plans. The few
-- heavy statements of this lab ask for more with a hint.
ALTER DATABASE SCOPED CONFIGURATION SET MAXDOP = 1;
GO
