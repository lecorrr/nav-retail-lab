-- Who may do what. Nobody gets rights on the tables: the procedures read them on the caller's behalf,
-- because the procedures and the tables have one owner (ownership chaining).
CREATE SCHEMA rpt;
GO
CREATE SCHEMA ops;
GO

CREATE ROLE ReportReader;
CREATE ROLE ReplenishmentPlanner;
GO

GRANT EXECUTE ON SCHEMA::rpt TO ReportReader;
GRANT EXECUTE, SELECT ON SCHEMA::repl TO ReplenishmentPlanner;
GO
