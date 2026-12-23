-- Who was in a deadlock, who lost, and over what: one row for each session of each deadlock. The event session
-- that records them, nav_deadlocks, is in db/setup.
CREATE OR ALTER PROCEDURE dbo.DeadlockReport
    @Since  datetime2(3) = NULL  -- the last seven days without it
AS
BEGIN
    SET NOCOUNT ON;

    SET @Since = COALESCE(@Since, DATEADD(DAY, -7, SYSUTCDATETIME()));

    CREATE TABLE #Deadlock
    (
        DeadlockNo  int           IDENTITY (1, 1) NOT NULL PRIMARY KEY,
        HappenedAt  datetime2(3)  NOT NULL,
        Report      xml           NOT NULL
    );
    -- Without the CAST, SQL Server compares timestamp_utc wrongly and finds nothing.
    INSERT INTO #Deadlock (HappenedAt, Report)
    SELECT
        CAST(f.timestamp_utc AS datetime2(3)),
        CAST(f.event_data AS xml).query('/event/data[@name = "xml_report"]/value/deadlock')
    FROM sys.fn_xe_file_target_read_file(N'nav_deadlocks*.xel', NULL, NULL, NULL) AS f
    WHERE CAST(f.timestamp_utc AS datetime2(3)) >= @Since
    ORDER BY f.timestamp_utc;

    SELECT
        d.DeadlockNo,
        d.HappenedAt,
        IIF(d.Report.exist('/deadlock/victim-list/victimProcess[@id = sql:column("s.ProcessId")]') = 1, 'lost', 'won')
            AS Outcome,
        s.LoginName,
        s.HostName,
        s.ProgramName,
        w.LockMode,
        w.ObjectName,
        w.IndexName,
        s.Statement
    FROM #Deadlock AS d
    CROSS APPLY d.Report.nodes('/deadlock/process-list/process') AS p (Process)
    CROSS APPLY
        (
            SELECT
                p.Process.value('@id', 'varchar(50)') AS ProcessId,
                p.Process.value('@loginname', 'nvarchar(128)') AS LoginName,
                p.Process.value('@hostname', 'nvarchar(128)') AS HostName,
                p.Process.value('@clientapp', 'nvarchar(128)') AS ProgramName,
                TRIM(NCHAR(10) + N' ' FROM p.Process.value('(inputbuf/text())[1]', 'nvarchar(4000)')) AS Statement
        ) AS s
    OUTER APPLY
        (
            -- What the session was waiting for when SQL Server stepped in.
            SELECT TOP (1)
                v.Waiter.value('@mode', 'varchar(10)') AS LockMode,
                r.Resource.value('@objectname', 'nvarchar(400)') AS ObjectName,
                r.Resource.value('@indexname', 'nvarchar(128)') AS IndexName
            FROM d.Report.nodes('/deadlock/resource-list/*') AS r (Resource)
            CROSS APPLY r.Resource.nodes('waiter-list/waiter') AS v (Waiter)
            WHERE v.Waiter.value('@id', 'varchar(50)') = s.ProcessId
        ) AS w
    ORDER BY d.DeadlockNo, Outcome;
END;
GO
GRANT EXECUTE ON dbo.DeadlockReport TO Operator;
GO
