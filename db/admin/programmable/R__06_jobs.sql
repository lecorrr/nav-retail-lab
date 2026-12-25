-- SQL Server Agent's jobs for one database. A job that is missing is created, and one that is there gets the
-- command and the times below. Its history stays, and so does its switch: a job somebody turned off stays off.
CREATE OR ALTER PROCEDURE dbo.CreateJobs
    @DatabaseName  sysname
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @Quoted nvarchar(300) = QUOTENAME(@DatabaseName, '''');
    DECLARE @Job TABLE
    (
        JobNo         int             NOT NULL PRIMARY KEY,
        Name          sysname         NOT NULL,
        StepDatabase  sysname         NOT NULL,
        Command       nvarchar(1000)  NOT NULL,
        EveryMinutes  int             NOT NULL,  -- 0 for once a day
        Weekday       int             NOT NULL,  -- 1 for Sunday, as in msdb; 0 for every day
        StartsAt      int             NOT NULL   -- hhmmss, in the server's time
    );
    INSERT INTO @Job (JobNo, Name, StepDatabase, Command, EveryMinutes, Weekday, StartsAt)
    VALUES
        (
            1, @DatabaseName + N' backup', DB_NAME(),
            N'EXEC dbo.BackupDatabase @DatabaseName = N' + @Quoted + N';', 15, 0, 0
        ),
        (
            2, @DatabaseName + N' maintenance', DB_NAME(),
            N'EXEC dbo.MaintainDatabase @DatabaseName = N' + @Quoted + N';', 0, 0, 20000
        ),
        (
            3, @DatabaseName + N' ledger check', @DatabaseName,
            N'EXEC ops.CheckLedgers @FailOnFinding = 1;', 0, 0, 30000
        ),
        (
            4, @DatabaseName + N' restore drill', DB_NAME(),
            N'EXEC dbo.RunRestoreDrill @DatabaseName = N' + @Quoted + N';', 0, 1, 40500
        ),
        (
            5, @DatabaseName + N' web orders', @DatabaseName,
            N'EXEC web.SettleOrders; EXEC web.RefreshOffers;', 5, 0, 0
        );

    DECLARE @JobNo int = 1, @Name sysname, @StepDatabase sysname, @Command nvarchar(1000);
    DECLARE @FrequencyType int, @FrequencyInterval int, @SubdayType int, @SubdayInterval int, @StartsAt int;
    WHILE @JobNo <= (SELECT MAX(JobNo) FROM @Job)
    BEGIN
        SELECT
            @Name = Name,
            @StepDatabase = StepDatabase,
            @Command = Command,
            @FrequencyType = IIF(Weekday = 0, 4, 8),  -- daily, weekly
            @FrequencyInterval = IIF(Weekday = 0, 1, Weekday),
            @SubdayType = IIF(EveryMinutes = 0, 1, 4),  -- at the time given, every so many minutes
            @SubdayInterval = EveryMinutes,
            @StartsAt = StartsAt
        FROM @Job
        WHERE JobNo = @JobNo;

        IF NOT EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = @Name)
        BEGIN
            EXEC msdb.dbo.sp_add_job @job_name = @Name, @owner_login_name = N'sa';
            EXEC msdb.dbo.sp_add_jobstep @job_name = @Name, @step_name = @Name;
            EXEC msdb.dbo.sp_add_jobschedule @job_name = @Name, @name = @Name, @freq_type = 4, @freq_interval = 1;
            EXEC msdb.dbo.sp_add_jobserver @job_name = @Name;
        END;
        -- Flag 8 keeps all that the last run printed. The job's history has room for the first 1024 characters,
        -- and in a restore the error comes after that.
        EXEC msdb.dbo.sp_update_jobstep
            @job_name = @Name, @step_id = 1, @database_name = @StepDatabase, @command = @Command, @flags = 8;
        EXEC msdb.dbo.sp_update_schedule
            @name = @Name,
            @freq_type = @FrequencyType,
            @freq_interval = @FrequencyInterval,
            @freq_subday_type = @SubdayType,
            @freq_subday_interval = @SubdayInterval,
            @freq_recurrence_factor = 1,
            @active_start_time = @StartsAt;
        SET @JobNo += 1;
    END;
END;
GO

-- Every job with its last run and its next, and the error if the last run failed.
CREATE OR ALTER PROCEDURE dbo.ListJobs
    @FailOnFailure  bit = 0  -- 1 raises an error after the list when the last run of a job failed
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        j.name AS Job,
        IIF(j.enabled = 1, 'on', 'off') AS Switch,
        CASE r.run_status WHEN 0 THEN 'failed' WHEN 1 THEN 'passed' WHEN 3 THEN 'cancelled' ELSE 'never run' END
            AS LastRun,
        msdb.dbo.agent_datetime(r.run_date, r.run_time) AS StartedAt,
        r.run_duration / 10000 * 3600 + r.run_duration / 100 % 100 * 60 + r.run_duration % 100 AS Seconds,
        a.next_scheduled_run_date AS NextRun,
        IIF(r.run_status <> 1, REPLACE(REPLACE(e.Text, NCHAR(13), N''), NCHAR(10), N' '), N'') AS Error
    INTO #Job
    FROM msdb.dbo.sysjobs AS j
    OUTER APPLY
        (
            -- One row for each time the Agent was started; the last has what is planned now.
            SELECT TOP (1) y.next_scheduled_run_date
            FROM msdb.dbo.sysjobactivity AS y
            WHERE y.job_id = j.job_id
            ORDER BY y.session_id DESC
        ) AS a
    OUTER APPLY
        (
            SELECT TOP (1) h.run_status, h.run_date, h.run_time, h.run_duration
            FROM msdb.dbo.sysjobhistory AS h
            WHERE h.job_id = j.job_id AND h.step_id = 1
            ORDER BY h.instance_id DESC
        ) AS r
    LEFT JOIN msdb.dbo.sysjobsteps AS t ON t.job_id = j.job_id AND t.step_id = 1
    LEFT JOIN msdb.dbo.sysjobstepslogs AS o ON o.step_uid = t.step_uid
    CROSS APPLY (SELECT SUBSTRING(o.log, CHARINDEX(N'Msg ', o.log), 1000) AS Text) AS e;

    SELECT Job, Switch, LastRun, StartedAt, Seconds, NextRun, Error FROM #Job ORDER BY Job;

    IF @FailOnFailure = 1 AND EXISTS (SELECT 1 FROM #Job WHERE LastRun = 'failed')
    BEGIN;
        THROW 55031, 'A job failed when it last ran.', 1;
    END;
END;
GO

-- Starts a job, waits until it is done and shows what it printed. An error in the job is an error here. If the
-- schedule has just started the job, this waits for that run.
CREATE OR ALTER PROCEDURE dbo.RunJob
    @JobName       sysname,
    @MinutesLimit  int = 60  -- stops waiting after this time; the job itself goes on
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @JobId uniqueidentifier = (SELECT job_id FROM msdb.dbo.sysjobs WHERE name = @JobName);
    IF @JobId IS NULL
    BEGIN;
        THROW 55032, 'There is no job of that name. dbo.ListJobs has them all.', 1;
    END;

    DECLARE @LastRun int =
        COALESCE((SELECT MAX(instance_id) FROM msdb.dbo.sysjobhistory WHERE job_id = @JobId), 0);
    DECLARE @Deadline datetime2(3) = DATEADD(MINUTE, @MinutesLimit, SYSDATETIME());
    DECLARE @Status int, @Line nvarchar(max);

    IF NOT EXISTS
        (
            SELECT 1
            FROM msdb.dbo.sysjobactivity AS a
            WHERE
                a.job_id = @JobId
                AND a.session_id = (SELECT MAX(s.session_id) FROM msdb.dbo.syssessions AS s)
                AND a.start_execution_date IS NOT NULL
                AND a.stop_execution_date IS NULL
        )
        EXEC msdb.dbo.sp_start_job @job_id = @JobId, @output_flag = 0;
    WHILE @Status IS NULL AND SYSDATETIME() < @Deadline
    BEGIN
        WAITFOR DELAY '00:00:00.500';
        -- Step 0 is the job as a whole and is written last.
        SELECT @Status = run_status
        FROM msdb.dbo.sysjobhistory
        WHERE job_id = @JobId AND step_id = 0 AND instance_id > @LastRun;
    END;
    IF @Status IS NULL
    BEGIN;
        THROW 55033, 'The job is still running. dbo.ListJobs shows when it is done.', 1;
    END;

    -- BACKUP and RESTORE count the pages of every file, which nobody needs to read.
    DECLARE Printed CURSOR LOCAL FAST_FORWARD FOR
        SELECT REPLACE(line.value, N' [SQLSTATE 01000]', N'')
        FROM msdb.dbo.sysjobsteps AS s
        INNER JOIN msdb.dbo.sysjobstepslogs AS o ON o.step_uid = s.step_uid
        CROSS APPLY STRING_SPLIT(REPLACE(o.log, NCHAR(13), N''), NCHAR(10), 1) AS line
        WHERE
            s.job_id = @JobId
            AND line.value NOT LIKE N'Processed % pages for database %'
            AND line.value NOT LIKE N'RESTORE LOG successfully processed %'
            AND line.value NOT LIKE N'This backup set contains records that were logged before %'
        ORDER BY line.ordinal;
    OPEN Printed;
    FETCH NEXT FROM Printed INTO @Line;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        -- sqlcmd shows the first 970 characters of a message and drops the rest.
        WHILE @Line <> N''
        BEGIN
            PRINT LEFT(@Line, 900);
            SET @Line = STUFF(@Line, 1, 900, N'');
        END;
        FETCH NEXT FROM Printed INTO @Line;
    END;
    IF @Status <> 1
    BEGIN;
        THROW 55034, 'The job failed. What it printed is above.', 1;
    END;
END;
GO
GRANT EXECUTE ON dbo.ListJobs TO Operator;
GRANT EXECUTE ON dbo.RunJob TO Operator;
GO
