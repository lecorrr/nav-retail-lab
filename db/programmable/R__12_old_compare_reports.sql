-- Runs every old-style report and the one that took its place on the company that is loaded, with the same arguments,
-- and lists how many rows differ and what each of the two took.
--
-- The new one runs once before it counts, so that both find the data in memory. Time and reads come from
-- sys.dm_exec_procedure_stats, because SET STATISTICS IO leaves out what functions read. INSERT ... EXEC, which
-- catches the rows, adds about two reads for each of them, to the old and the new alike.
CREATE OR ALTER PROCEDURE old.CompareReports
    @Report            sysname = NULL,  -- all of them without it
    @FailOnDifference  bit = 0          -- 1 raises an error after the list when a row differs, for scripts
AS
BEGIN
    SET NOCOUNT, XACT_ABORT ON;

    DECLARE @LastDate date = (SELECT LastDate FROM sim.LoadedCompany WHERE FinishedAt IS NOT NULL);
    IF @LastDate IS NULL
    BEGIN;
        THROW 56001, 'There is no company to compare the reports on. Load one with: make load', 1;
    END;

    DECLARE @OnDate nvarchar(20) = QUOTENAME(CONVERT(char(8), DATEADD(DAY, -20, @LastDate), 112), '''');
    DECLARE @Quarter nvarchar(100) = CONCAT(
        N'@FromDate = ', QUOTENAME(CONVERT(char(8), DATEADD(DAY, -83, @LastDate), 112), ''''),
        N', @ToDate = ', QUOTENAME(CONVERT(char(8), @LastDate, 112), '''')
    );
    -- The item that was sold on the most days in one store, and that store.
    DECLARE @Busiest nvarchar(100);
    SELECT TOP (1)
        @Busiest = CONCAT(
            N'@ItemNo = N', QUOTENAME([Item No_], ''''), N', @LocationCode = N', QUOTENAME([Location Code], '''')
        )
    FROM nav.[Item Ledger Entry]
    WHERE [Entry Type] = 1
    GROUP BY [Item No_], [Location Code]
    ORDER BY COUNT(*) DESC, [Item No_] ASC, [Location Code] ASC;

    CREATE TABLE #Comparison
    (
        ComparisonId   int             IDENTITY (1, 1) NOT NULL PRIMARY KEY,
        Report         sysname         COLLATE DATABASE_DEFAULT NOT NULL,
        Arguments      nvarchar(200)   COLLATE DATABASE_DEFAULT NOT NULL,
        RowsCompared   int             NULL,
        RowsDifferent  int             NULL,
        OldMs          decimal(19, 1)  NULL,
        NewMs          decimal(19, 1)  NULL,
        OldReads       bigint          NULL,
        NewReads       bigint          NULL
    );
    INSERT INTO #Comparison (Report, Arguments)
    SELECT r.Name, r.Arguments
    FROM
        (VALUES
            (1, N'StockOnDate', CONCAT(N'@OnDate = ', @OnDate)),
            (2, N'StockTurnover', @Quarter),
            (3, N'StockSheet', @Quarter),
            (4, N'ItemCard', @Busiest),
            (5, N'BestSellers', @Quarter)
        ) AS r (ReportNo, Name, Arguments)
    WHERE @Report IS NULL OR r.Name = @Report
    ORDER BY r.ReportNo;
    IF @@ROWCOUNT = 0
    BEGIN;
        THROW 56002, 'There is no old-style report of that name.', 1;
    END;

    DECLARE @ComparisonId int = 1, @Name sysname, @OldCall nvarchar(500), @NewCall nvarchar(500);
    DECLARE @Columns nvarchar(max), @Definitions nvarchar(max), @Sql nvarchar(max), @Rows int, @Different int;
    WHILE @ComparisonId <= (SELECT MAX(ComparisonId) FROM #Comparison)
    BEGIN
        SELECT
            @Name = Report,
            @OldCall = CONCAT(N'EXEC old.', QUOTENAME(Report), N' ', Arguments),
            @NewCall = CONCAT(N'EXEC rpt.', QUOTENAME(Report), N' ', Arguments)
        FROM #Comparison
        WHERE ComparisonId = @ComparisonId;

        SELECT
            @Columns = STRING_AGG(CAST(QUOTENAME(name) AS nvarchar(max)), N', ') WITHIN GROUP (ORDER BY column_ordinal),
            @Definitions = STRING_AGG(
                CAST(CONCAT(
                    QUOTENAME(name), N' ', system_type_name,
                    CASE WHEN collation_name IS NOT NULL THEN N' COLLATE DATABASE_DEFAULT' END, N' NULL'
                ) AS nvarchar(max)), N', '
            ) WITHIN GROUP (ORDER BY column_ordinal)
        FROM sys.dm_exec_describe_first_result_set(@NewCall, NULL, 0);

        -- The rows are counted before they are compared: EXCEPT alone would not see one that comes twice.
        SET @Sql = CONCAT(
            N'CREATE TABLE #Old (', @Definitions, N'); CREATE TABLE #New (', @Definitions, N');
            INSERT INTO #New ', @NewCall, N';
            TRUNCATE TABLE #New;
            INSERT INTO #Old ', @OldCall, N';
            INSERT INTO #New ', @NewCall, N';
            SELECT @Rows = COUNT(*) FROM #New;
            WITH OldRow AS (SELECT ', @Columns, N', COUNT(*) AS Copies FROM #Old GROUP BY ', @Columns, N'),
            NewRow AS (SELECT ', @Columns, N', COUNT(*) AS Copies FROM #New GROUP BY ', @Columns, N')
            SELECT @Different = COUNT(*)
            FROM
                (
                    (SELECT * FROM OldRow EXCEPT SELECT * FROM NewRow)
                    UNION ALL
                    (SELECT * FROM NewRow EXCEPT SELECT * FROM OldRow)
                ) AS d;'
        );
        EXEC sys.sp_executesql @Sql,
            N'@Rows int OUTPUT, @Different int OUTPUT',
            @Rows = @Rows OUTPUT, @Different = @Different OUTPUT;

        -- A procedure has a plan, and a row here, for every combination of SET options it was called with.
        UPDATE c
        SET
            c.RowsCompared = @Rows,
            c.RowsDifferent = @Different,
            c.OldMs = o.last_elapsed_time / 1000.0,
            c.NewMs = n.last_elapsed_time / 1000.0,
            c.OldReads = o.last_logical_reads,
            c.NewReads = n.last_logical_reads
        FROM #Comparison AS c
        OUTER APPLY
            (
                SELECT TOP (1) s.last_elapsed_time, s.last_logical_reads
                FROM sys.dm_exec_procedure_stats AS s
                WHERE s.database_id = DB_ID() AND s.object_id = OBJECT_ID(CONCAT(N'old.', QUOTENAME(@Name)))
                ORDER BY s.last_execution_time DESC
            ) AS o
        OUTER APPLY
            (
                SELECT TOP (1) s.last_elapsed_time, s.last_logical_reads
                FROM sys.dm_exec_procedure_stats AS s
                WHERE s.database_id = DB_ID() AND s.object_id = OBJECT_ID(CONCAT(N'rpt.', QUOTENAME(@Name)))
                ORDER BY s.last_execution_time DESC
            ) AS n
        WHERE c.ComparisonId = @ComparisonId;

        SET @ComparisonId += 1;
    END;

    SELECT Report, Arguments, RowsCompared, RowsDifferent, OldMs, NewMs, OldReads, NewReads
    FROM #Comparison
    ORDER BY ComparisonId;

    IF @FailOnDifference = 1 AND EXISTS (SELECT 1 FROM #Comparison WHERE RowsDifferent <> 0)
    BEGIN;
        THROW 56003, 'An old report and the new one do not agree. RowsDifferent says in how many rows.', 1;
    END;
END;
GO
