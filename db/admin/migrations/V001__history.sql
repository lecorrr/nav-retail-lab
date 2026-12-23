-- The server's own database: the procedures that look after the company's database, and the history of what
-- they did. It stands apart so that neither goes away when the company is restored or lost.

CREATE TABLE dbo.RestoreDrill
(
    RestoreDrillId  int             IDENTITY (1, 1) NOT NULL,
    DatabaseName    sysname         NOT NULL,
    StartedAt       datetime2(0)    NOT NULL CONSTRAINT DF_RestoreDrill_StartedAt DEFAULT (SYSDATETIME()),
    StopAt          datetime2(3)    NULL,  -- the moment the copy was restored to; null if it never got that far
    BackupFiles     int             NULL,
    RestoreSeconds  decimal(9, 1)   NULL,
    CheckSeconds    decimal(9, 1)   NULL,
    Outcome         varchar(10)     NOT NULL CONSTRAINT DF_RestoreDrill_Outcome DEFAULT ('Running'),
    Problem         nvarchar(2048)  NULL,  -- null unless it failed
    CONSTRAINT PK_RestoreDrill PRIMARY KEY CLUSTERED (RestoreDrillId),
    CONSTRAINT CK_RestoreDrill_Outcome CHECK (Outcome IN ('Running', 'Passed', 'Failed')),
    CONSTRAINT CK_RestoreDrill_Problem CHECK ((Outcome = 'Failed' AND Problem IS NOT NULL) OR Problem IS NULL)
);

-- One row per index or statistics that maintenance worked on.
CREATE TABLE dbo.MaintenanceStep
(
    MaintenanceStepId  int             IDENTITY (1, 1) NOT NULL,
    DatabaseName       sysname         NOT NULL,
    StartedAt          datetime2(0)    NOT NULL,
    Seconds            decimal(9, 1)   NOT NULL,
    Statement          nvarchar(1000)  NOT NULL,
    Reason             nvarchar(200)   NOT NULL,
    Problem            nvarchar(2048)  NULL,  -- null when it went through
    CONSTRAINT PK_MaintenanceStep PRIMARY KEY CLUSTERED (MaintenanceStepId)
);
GO

-- Whoever watches over the jobs. Backups, restores and maintenance run inside SQL Server Agent's jobs, which an
-- operator may start; the procedures behind them stay with the administrator.
CREATE ROLE Operator;
GO
