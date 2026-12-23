"""dbo.MaintainDatabase: what it works on, and what it leaves alone."""

from __future__ import annotations

from collections.abc import Iterator

import pymssql
import pytest
from conftest import COMPANY_DB, Database

FULLNESS = (
    "SELECT avg_page_space_used_in_percent FROM sys.dm_db_index_physical_stats"
    "(DB_ID(), OBJECT_ID('dbo.Shelf'), 1, NULL, 'SAMPLED')"
)


@pytest.fixture
def shelf(db: Database) -> Iterator[Database]:
    """A table of 200 full pages, ten rows on each, with statistics that are up to date."""
    db.run("DROP TABLE IF EXISTS dbo.Shelf")
    db.run("CREATE TABLE dbo.Shelf (No int NOT NULL CONSTRAINT PK_Shelf PRIMARY KEY, Goods char(780) NOT NULL)")
    db.run("INSERT INTO dbo.Shelf (No, Goods) SELECT 10 * N, 'x' FROM util.Number WHERE N <= 2000 ORDER BY N")
    db.run("UPDATE STATISTICS dbo.Shelf WITH FULLSCAN")
    yield db
    db.run("DROP TABLE dbo.Shelf")


def split_every_page(shelf: Database) -> None:
    """One row more on each full page, and SQL Server moves half of the page to a new one."""
    shelf.run("INSERT INTO dbo.Shelf (No, Goods) SELECT 100 * N - 45, 'y' FROM util.Number WHERE N <= 200")
    shelf.run("UPDATE STATISTICS dbo.Shelf WITH FULLSCAN")
    assert shelf.value(FULLNESS) < 65


def maintain(admin: Database, **settings: int) -> list[tuple[str, str | None]]:
    """Runs maintenance and returns what it did to the shelf, with the error if there was one."""
    options = "".join(f", @{name} = {value:d}" for name, value in settings.items())
    admin.run(f"EXEC dbo.MaintainDatabase '{COMPANY_DB}'{options}")
    steps = admin.rows("SELECT Statement, Problem FROM dbo.MaintenanceStep WHERE Statement LIKE '%%Shelf%%'")
    admin.run("DELETE FROM dbo.MaintenanceStep")
    return [(" ".join(row["Statement"].split()[:2]), row["Problem"]) for row in steps]


def test_a_table_in_good_order_is_left_alone(admin: Database, shelf: Database) -> None:
    assert maintain(admin, SmallestIndexPages=50) == []


def test_statistics_that_are_behind_are_updated(admin: Database, shelf: Database) -> None:
    shelf.run("UPDATE dbo.Shelf SET Goods = 'y' WHERE No <= 1000")
    assert maintain(admin) == []  # the statistics are on the number, and that is the same
    shelf.run("UPDATE dbo.Shelf SET No += 30000 WHERE No <= 1000")
    assert maintain(admin) == [("UPDATE STATISTICS", None)]
    changes = shelf.value("SELECT modification_counter FROM sys.dm_db_stats_properties(OBJECT_ID('dbo.Shelf'), 1)")
    assert changes == 0
    assert maintain(admin) == []


def test_half_empty_pages_are_packed(admin: Database, shelf: Database) -> None:
    split_every_page(shelf)
    assert maintain(admin, SmallestIndexPages=50) == [("ALTER INDEX", None)]
    assert shelf.value(FULLNESS) > 90


def test_pages_left_half_empty_on_purpose_stay_so(admin: Database, shelf: Database) -> None:
    shelf.run("ALTER INDEX PK_Shelf ON dbo.Shelf REBUILD WITH (FILLFACTOR = 50)")
    assert shelf.value(FULLNESS) < 65
    assert maintain(admin, SmallestIndexPages=50) == []


def test_a_small_index_is_not_worth_packing(admin: Database, shelf: Database) -> None:
    split_every_page(shelf)
    assert maintain(admin) == []


def test_a_busy_table_has_to_wait_for_the_next_night(
    admin: Database, shelf: Database, second_connection: Database
) -> None:
    split_every_page(shelf)
    second_connection.run("BEGIN TRANSACTION")
    second_connection.run("UPDATE dbo.Shelf WITH (TABLOCKX) SET Goods = 'y'")
    [(statement, problem)] = maintain(admin, SmallestIndexPages=50)
    second_connection.run("ROLLBACK TRANSACTION")
    assert statement == "ALTER INDEX"
    assert problem is not None
    assert "Lock request time out" in problem


def test_nothing_new_starts_after_the_time_is_up(admin: Database, shelf: Database) -> None:
    split_every_page(shelf)
    assert maintain(admin, SmallestIndexPages=50, MinutesLimit=0) == []


def test_an_unknown_database_is_refused(admin: Database) -> None:
    with pytest.raises(pymssql.Error, match="no database of that name"):
        admin.run("EXEC dbo.MaintainDatabase 'nowhere'")
