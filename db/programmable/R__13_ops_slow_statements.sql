-- Where the time goes: the statements that took the most of it in the last days, from Query Store.
--
-- They are sorted by their total and not by the slowest run. A statement of 0.2 ms that a report runs 20,000 times
-- costs more than one of two seconds, and one by one nobody would notice it.
CREATE OR ALTER PROCEDURE ops.SlowStatements
    @Days   int = 7,
    @Lines  int = 10
-- As the owner, because SQL Server hides the names of procedures from everyone who may not run them.
WITH EXECUTE AS OWNER
AS
BEGIN
    SET NOCOUNT ON;

    SELECT TOP (@Lines)
        COALESCE(OBJECT_SCHEMA_NAME(q.object_id) + N'.' + OBJECT_NAME(q.object_id), N'') AS Module,
        SUM(s.count_executions) AS Runs,
        CAST(SUM(s.avg_duration * s.count_executions) / 1000000 AS decimal(19, 3)) AS TotalSeconds,
        CAST(SUM(s.avg_duration * s.count_executions) / SUM(s.count_executions) / 1000 AS decimal(19, 2)) AS AverageMs,
        CAST(SUM(s.avg_logical_io_reads * s.count_executions) / SUM(s.count_executions) AS decimal(19, 0))
            AS AverageReads,
        COUNT(DISTINCT p.plan_id) AS Plans,
        LEFT(one_line.Text, 100) AS Statement
    FROM sys.query_store_runtime_stats AS s
    INNER JOIN sys.query_store_plan AS p ON p.plan_id = s.plan_id
    INNER JOIN sys.query_store_query AS q ON q.query_id = p.query_id
    INNER JOIN sys.query_store_query_text AS t ON t.query_text_id = q.query_text_id
    CROSS APPLY
        (
            -- Query Store puts the parameters in front of a statement: (@ItemNo nvarchar(20),@Day date)SELECT ...
            SELECT
                CASE
                    WHEN t.query_sql_text LIKE N'(@%' THEN
                        STUFF(t.query_sql_text, 1, PATINDEX(N'%)[A-Za-z]%', t.query_sql_text), N'')
                    ELSE t.query_sql_text
                END COLLATE Latin1_General_BIN2 AS Text
        ) AS bare
    CROSS APPLY
        (
            -- Line breaks become spaces, and then any number of spaces becomes one.
            SELECT
                REPLACE(REPLACE(REPLACE(
                    TRANSLATE(bare.Text, NCHAR(9) + NCHAR(10) + NCHAR(13), N'   '),
                    N' ', NCHAR(1) + NCHAR(2)), NCHAR(2) + NCHAR(1), N''), NCHAR(1) + NCHAR(2), N' ') AS Text
        ) AS one_line
    WHERE s.last_execution_time >= DATEADD(DAY, -@Days, SYSDATETIMEOFFSET())
    GROUP BY q.query_id, q.object_id, one_line.Text
    ORDER BY SUM(s.avg_duration * s.count_executions) DESC;
END;
GO
