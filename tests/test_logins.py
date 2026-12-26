"""What each login may do: its own work, and nothing else."""

from __future__ import annotations

from collections.abc import Callable, Iterator

import pymssql
import pytest
from conftest import ADMIN_DB, COMPANY_DB, Company, Database

ALLOWED = {
    "nav_reports": {
        "EXEC rpt.StockOnDate @OnDate = '20260601'",
        "EXEC rpt.BestSellers @FromDate = '20260601', @ToDate = '20260601'",
        "EXEC rpt.OpenWebOrders",
        "EXEC rpt.StockAgainstLedger @OnDate = '20260601'",
        "EXEC rpt.TillsAgainstLedger @FromDate = '20260601', @ToDate = '20260601'",
    },
    "nav_planner": {"EXEC repl.CreateProposal @AsOfDate = '20260601'"},
    "nav_operator": {"EXEC ops.CheckLedgers", "EXEC ops.SlowStatements"},
    "nav_counter": {"EXEC cnt.ListOpenCounts"},
    "nav_supervisor": {"EXEC cnt.ListOpenCounts", "EXEC cnt.ListLocations"},
    "nav_webshop": {"EXEC web.ListLocations", "EXEC web.ListPrices", "EXEC web.ListStock"},
    "nav_accountant": {"EXEC vat.MakeInvoices '20260601', '20260601'", "EXEC bas.ListDocuments"},
}
FOR_NOBODY = {
    "SELECT TOP (1) 1 AS x FROM nav.[Item]",
    "SELECT TOP (1) 1 AS x FROM dbo.[Lab Retail$Item]",
    "EXEC sim.LoadCompany @ScaleName = 'tiny'",
    "EXEC old.StockOnDate @OnDate = '20260601'",
    "EXEC old.CompareReports",
    "EXEC web.SettleOrders",
    "EXEC till.TakeDocuments 0x",
}

type Connect = Callable[[str, str], Database]


@pytest.fixture
def connect(company: Company) -> Iterator[Connect]:
    opened: list[Database] = []

    def run(login: str, database: str) -> Database:
        opened.append(Database(database, login))
        return opened[-1]

    yield run
    for database in opened:
        database.close()


@pytest.mark.parametrize("login", ALLOWED)
def test_a_login_does_its_own_work_and_nothing_else(connect: Connect, login: str) -> None:
    database = connect(login, COMPANY_DB)
    for statement in sorted(ALLOWED[login]):
        database.run(statement)
    for forbidden in sorted(FOR_NOBODY.union(*ALLOWED.values()) - ALLOWED[login]):
        with pytest.raises(pymssql.Error, match="permission was denied"):
            database.run(forbidden)


def test_the_operator_starts_jobs_but_makes_no_backups_of_his_own(jobs: Database, connect: Connect) -> None:
    operator = connect("nav_operator", ADMIN_DB)
    operator.run(f"EXEC dbo.RunJob '{COMPANY_DB} backup'")
    assert any(row["LastRun"] == "passed" for row in operator.rows("EXEC dbo.ListJobs"))
    operator.rows("EXEC dbo.DeadlockReport")
    for forbidden in (
        f"EXEC dbo.BackupDatabase '{COMPANY_DB}'",
        f"EXEC dbo.RestoreCopy '{COMPANY_DB}', 'mine'",
        f"EXEC dbo.CreateJobs '{COMPANY_DB}'",
    ):
        with pytest.raises(pymssql.Error, match="permission was denied"):
            operator.run(forbidden)
    with pytest.raises(pymssql.Error, match="BACKUP DATABASE is terminating abnormally"):
        operator.run(f"BACKUP DATABASE {COMPANY_DB} TO DISK = '/backup/mine.bak'")


@pytest.mark.parametrize("login", sorted(ALLOWED.keys() - {"nav_operator"}))
def test_the_admin_database_is_closed_to_the_others(connect: Connect, login: str) -> None:
    with pytest.raises(pymssql.Error, match="Login failed"):
        connect(login, ADMIN_DB)
