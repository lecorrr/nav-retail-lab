-- The logins that the everyday commands use instead of sa, and what each may do. Runs after the migrations,
-- which create the roles. Safe to repeat: passwords follow .env, and a user whose login has gone, as after a
-- restore on another server, is tied to it again.
-- sqlcmd fills in the names of the databases, and takes the passwords from its environment.

IF SUSER_ID(N'nav_reports') IS NULL
    CREATE LOGIN nav_reports WITH PASSWORD = N'$(NAV_REPORTS_PASSWORD)';
IF SUSER_ID(N'nav_planner') IS NULL
    CREATE LOGIN nav_planner WITH PASSWORD = N'$(NAV_PLANNER_PASSWORD)';
IF SUSER_ID(N'nav_operator') IS NULL
    CREATE LOGIN nav_operator WITH PASSWORD = N'$(NAV_OPERATOR_PASSWORD)';
IF SUSER_ID(N'nav_counter') IS NULL
    CREATE LOGIN nav_counter WITH PASSWORD = N'$(NAV_COUNTER_PASSWORD)';
IF SUSER_ID(N'nav_supervisor') IS NULL
    CREATE LOGIN nav_supervisor WITH PASSWORD = N'$(NAV_SUPERVISOR_PASSWORD)';
IF SUSER_ID(N'nav_webshop') IS NULL
    CREATE LOGIN nav_webshop WITH PASSWORD = N'$(NAV_WEBSHOP_PASSWORD)';
IF SUSER_ID(N'nav_accountant') IS NULL
    CREATE LOGIN nav_accountant WITH PASSWORD = N'$(NAV_ACCOUNTANT_PASSWORD)';
ALTER LOGIN nav_reports WITH PASSWORD = N'$(NAV_REPORTS_PASSWORD)';
ALTER LOGIN nav_planner WITH PASSWORD = N'$(NAV_PLANNER_PASSWORD)';
ALTER LOGIN nav_operator WITH PASSWORD = N'$(NAV_OPERATOR_PASSWORD)';
ALTER LOGIN nav_counter WITH PASSWORD = N'$(NAV_COUNTER_PASSWORD)';
ALTER LOGIN nav_supervisor WITH PASSWORD = N'$(NAV_SUPERVISOR_PASSWORD)';
ALTER LOGIN nav_webshop WITH PASSWORD = N'$(NAV_WEBSHOP_PASSWORD)';
ALTER LOGIN nav_accountant WITH PASSWORD = N'$(NAV_ACCOUNTANT_PASSWORD)';
-- Reading the recorded deadlocks takes this right.
GRANT VIEW SERVER STATE TO nav_operator;
GO

-- The company: reports, proposals, the ledger check, the two sides of a stock count, the web shop, and the accounts.
-- None of the seven can read a table.
USE [$(CompanyDatabase)];
GO
IF USER_ID(N'nav_reports') IS NULL
    CREATE USER nav_reports FOR LOGIN nav_reports;
IF USER_ID(N'nav_planner') IS NULL
    CREATE USER nav_planner FOR LOGIN nav_planner;
IF USER_ID(N'nav_operator') IS NULL
    CREATE USER nav_operator FOR LOGIN nav_operator;
IF USER_ID(N'nav_counter') IS NULL
    CREATE USER nav_counter FOR LOGIN nav_counter;
IF USER_ID(N'nav_supervisor') IS NULL
    CREATE USER nav_supervisor FOR LOGIN nav_supervisor;
IF USER_ID(N'nav_webshop') IS NULL
    CREATE USER nav_webshop FOR LOGIN nav_webshop;
IF USER_ID(N'nav_accountant') IS NULL
    CREATE USER nav_accountant FOR LOGIN nav_accountant;
ALTER USER nav_reports WITH LOGIN = nav_reports;
ALTER USER nav_planner WITH LOGIN = nav_planner;
ALTER USER nav_operator WITH LOGIN = nav_operator;
ALTER USER nav_counter WITH LOGIN = nav_counter;
ALTER USER nav_supervisor WITH LOGIN = nav_supervisor;
ALTER USER nav_webshop WITH LOGIN = nav_webshop;
ALTER USER nav_accountant WITH LOGIN = nav_accountant;
ALTER ROLE ReportReader ADD MEMBER nav_reports;
ALTER ROLE ReplenishmentPlanner ADD MEMBER nav_planner;
ALTER ROLE Operator ADD MEMBER nav_operator;
ALTER ROLE StockCounter ADD MEMBER nav_counter;
ALTER ROLE StockCountSupervisor ADD MEMBER nav_supervisor;
ALTER ROLE WebShop ADD MEMBER nav_webshop;
ALTER ROLE Accountant ADD MEMBER nav_accountant;
GO

USE [$(AdminDatabase)];
GO
IF USER_ID(N'nav_operator') IS NULL
    CREATE USER nav_operator FOR LOGIN nav_operator;
ALTER USER nav_operator WITH LOGIN = nav_operator;
ALTER ROLE Operator ADD MEMBER nav_operator;
GO

-- SQLAgentOperatorRole may start any job, but not change one. The procedures in the admin database read these
-- tables with the rights of whoever calls them.
USE msdb;
GO
IF USER_ID(N'nav_operator') IS NULL
    CREATE USER nav_operator FOR LOGIN nav_operator;
ALTER USER nav_operator WITH LOGIN = nav_operator;
ALTER ROLE SQLAgentOperatorRole ADD MEMBER nav_operator;
GRANT SELECT ON dbo.sysjobs TO nav_operator;
GRANT SELECT ON dbo.sysjobhistory TO nav_operator;
GRANT SELECT ON dbo.sysjobactivity TO nav_operator;
GRANT SELECT ON dbo.syssessions TO nav_operator;
GRANT SELECT ON dbo.sysjobsteps TO nav_operator;
GRANT SELECT ON dbo.sysjobstepslogs TO nav_operator;
GRANT EXECUTE ON dbo.agent_datetime TO nav_operator;
GO
