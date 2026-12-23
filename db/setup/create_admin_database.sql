-- Creates the server's own database if it is not there, and the recording of deadlocks. Safe to repeat.
-- sqlcmd fills in the name: make up passes nav_admin, make test passes nav_admin_test.

-- With the server's collation, so that its names compare with those in msdb.
IF DB_ID(N'$(DatabaseName)') IS NULL
    CREATE DATABASE [$(DatabaseName)];
GO

-- Not backed up: this repository holds its procedures, and its history is no loss.
ALTER DATABASE [$(DatabaseName)] SET RECOVERY SIMPLE;
GO

-- SQL Server records deadlocks by itself in the session system_health, but among so much else that they are soon
-- overwritten. This session has nothing else in it and keeps the last 50 MB.
IF NOT EXISTS (SELECT 1 FROM sys.server_event_sessions WHERE name = N'nav_deadlocks')
    CREATE EVENT SESSION nav_deadlocks ON SERVER
    ADD EVENT sqlserver.xml_deadlock_report
    ADD TARGET package0.event_file (SET filename = N'nav_deadlocks.xel', max_file_size = (10), max_rollover_files = (5))
    WITH (MAX_DISPATCH_LATENCY = 3 SECONDS, STARTUP_STATE = ON);
IF NOT EXISTS (SELECT 1 FROM sys.dm_xe_sessions WHERE name = N'nav_deadlocks')
    ALTER EVENT SESSION nav_deadlocks ON SERVER STATE = START;
GO
