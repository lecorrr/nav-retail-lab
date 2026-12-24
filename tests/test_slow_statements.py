"""ops.SlowStatements: what Query Store recorded, with the procedure it belongs to."""

from __future__ import annotations

import datetime as dt
from collections.abc import Iterator

import pytest
from conftest import COMPANY_DB, Company, Database


@pytest.fixture
def recorded(company: Company, db: Database) -> Iterator[Database]:
    """Query Store that is empty and keeps every statement. By itself it skips the cheap ones, and here all are."""
    db.run("ALTER DATABASE CURRENT SET QUERY_STORE CLEAR")
    db.run("ALTER DATABASE CURRENT SET QUERY_STORE (QUERY_CAPTURE_MODE = ALL)")
    yield db
    db.run("ALTER DATABASE CURRENT SET QUERY_STORE (QUERY_CAPTURE_MODE = AUTO)")


def test_a_cheap_statement_that_runs_too_often_is_found(company: Company, recorded: Database) -> None:
    for number in range(2, 50):
        company.item(f"10{number:02}")
    company.post("CENTRAL", 1, dt.date(2026, 6, 1))
    recorded.rows("EXEC old.StockOnDate @OnDate = '20260601'")
    operator = Database(COMPANY_DB, "nav_operator")
    slow = operator.rows("EXEC ops.SlowStatements @Lines = 1000")
    assert len(operator.rows("EXEC ops.SlowStatements @Lines = 2")) == 2
    assert operator.rows("EXEC ops.SlowStatements @Days = 0") == []
    operator.close()
    [function] = [row for row in slow if row["Module"] == "old.StockQuantity"]
    # Once for each of the 49 items, and three times more for the one in stock: NULLIF asks twice.
    assert function["Runs"] == 52
    assert function["Statement"].startswith("SELECT @Quantity = SUM([Quantity]) FROM nav.[Item Ledger Entry] ")
    totals = [row["TotalSeconds"] for row in slow]
    assert totals == sorted(totals, reverse=True)
