"""The old-style reports against the ones that took their place: the same rows, the same columns, and the few
differences that are meant."""

from __future__ import annotations

import datetime as dt
from decimal import Decimal

import pymssql
import pytest
from conftest import SALE, Company, Database, Row, Value
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st

REPORTS = ("StockOnDate", "StockTurnover", "StockSheet", "ItemCard", "BestSellers")
JUNE_1 = dt.date(2026, 6, 1)
JUNE_30 = dt.date(2026, 6, 30)
DAY = dt.timedelta(days=1)

every_report = pytest.mark.parametrize("report", REPORTS)


def run(  # noqa: PLR0913 - a report and what to show in it
    db: Database,
    version: str,
    report: str,
    first: dt.date = JUNE_1,
    last: dt.date = JUNE_30,
    *,
    location: str | None = None,
    item: str = "1001",
) -> list[Row]:
    """The rows of a report in the version asked for, "old" or "new"."""
    arguments: dict[str, Value] = {"LocationCode": location}
    if report == "StockOnDate":
        arguments["OnDate"] = f"{last:%Y%m%d}"
    else:
        arguments |= {"FromDate": f"{first:%Y%m%d}", "ToDate": f"{last:%Y%m%d}"}
    if report == "ItemCard":
        arguments["ItemNo"] = item
    schema = {"old": "old", "new": "rpt"}[version]
    options = ", ".join(f"@{name} = %s" for name in arguments)
    return db.rows(f"EXEC {schema}.{report} {options}", *arguments.values())


@every_report
@pytest.mark.parametrize("location", [None, "S002"])
@pytest.mark.parametrize("days", [7, 84])
def test_both_give_the_same_rows_for_a_whole_company(
    tiny: Database, report: str, location: str | None, days: int
) -> None:
    item = tiny.value("SELECT TOP (1) ItemNo FROM sim.StoreItem WHERE LocationCode = 'S002' ORDER BY WeeklyMean DESC")
    last = dt.date(2026, 12, 13)  # a Sunday with goods on the shelves, on the road and sold
    new = run(tiny, "new", report, last - (days - 1) * DAY, last, location=location, item=item)
    assert new
    assert run(tiny, "old", report, last - (days - 1) * DAY, last, location=location, item=item) == new


def test_the_comparison_finds_no_difference_and_less_work(tiny: Database) -> None:
    compared = tiny.rows("EXEC old.CompareReports")
    assert [row["Report"] for row in compared] == list(REPORTS)
    for row in compared:
        assert (row["RowsCompared"] > 0, row["RowsDifferent"]) == (True, 0), row
        assert row["NewReads"] < row["OldReads"], row


movements = st.lists(
    st.tuples(
        st.sampled_from(["CENTRAL", "S001", "S002"]),
        st.sampled_from(["1001", "1002", "1003"]),
        st.integers(0, 20),  # days after the first of May; the reports show the 6th to the 16th
        st.integers(0, 4),  # entry type
        st.integers(-9, 9).filter(bool),
        st.integers(1, 20),  # cost of one
        st.sampled_from([Decimal("-12.50"), Decimal(0), Decimal(100), Decimal(250)]),  # few amounts, many equal ones
    ),
    max_size=12,
)


@settings(max_examples=25, deadline=None, suppress_health_check=[HealthCheck.function_scoped_fixture])
@given(movements=movements, location=st.sampled_from([None, "S001"]), shown=st.sampled_from(["1001", "1002"]))
def test_both_give_the_same_rows_for_any_ledger(
    db: Database, movements: list[tuple[str, str, int, int, int, int, Decimal]], location: str | None, shown: str
) -> None:
    db.clear()
    company = Company(db)
    for code in ("CENTRAL", "S001", "S002"):
        company.location(code)
    for item, category in (("1001", "TOYS"), ("1002", "FOOD"), ("1003", "TOYS")):
        company.item(item, category=category)
    for code, item, day, entry_type, quantity, unit_cost, sales in movements:
        company.post(
            code,
            quantity,
            dt.date(2026, 5, 1) + day * DAY,
            item=item,
            entry_type=entry_type,
            cost=quantity * unit_cost,
            sales=sales if entry_type == SALE else 0,
        )
    for report in REPORTS:
        old, new = (
            run(db, version, report, dt.date(2026, 5, 6), dt.date(2026, 5, 16), location=location, item=shown)
            for version in ("old", "new")
        )
        assert old == new, report


@every_report
def test_a_caller_cannot_tell_them_apart(db: Database, report: str) -> None:
    for question in (
        "SELECT name, system_type_name FROM sys.dm_exec_describe_first_result_set_for_object(OBJECT_ID(%s), 0)"
        " ORDER BY column_ordinal",
        "SELECT name FROM sys.parameters WHERE object_id = OBJECT_ID(%s) ORDER BY parameter_id",
    ):
        answer = db.rows(question, f"rpt.{report}")
        assert answer
        assert db.rows(question, f"old.{report}") == answer


def test_every_old_report_has_a_successor(db: Database) -> None:
    procedures = db.rows("SELECT OBJECT_SCHEMA_NAME(object_id) AS place, name FROM sys.procedures")
    old = {row["name"] for row in procedures if row["place"] == "old"} - {"CompareReports"}
    assert old == set(REPORTS) <= {row["name"] for row in procedures if row["place"] == "rpt"}


# From here on, what the old ones get wrong.


@every_report
def test_only_the_new_ones_count_a_closing_date(company: Company, db: Database, report: str) -> None:
    company.post("CENTRAL", 10, JUNE_1 - DAY)
    company.post("CENTRAL", -1, JUNE_30, sales=15)
    without = run(db, "new", report)
    company.post("CENTRAL", -2, dt.datetime(2026, 6, 30, 23, 59, 59), sales=30)
    assert run(db, "old", report) == without
    assert run(db, "new", report) != without


@every_report
def test_only_the_old_ones_count_what_is_not_committed(
    company: Company, db: Database, second_connection: Database, report: str
) -> None:
    company.post("CENTRAL", 10, JUNE_1 - DAY)
    company.post("CENTRAL", -1, JUNE_1, sales=15)
    committed = run(db, "new", report)
    posting = Company(second_connection)
    posting.entry_no = company.entry_no
    second_connection.run("BEGIN TRANSACTION")
    posting.post("CENTRAL", -2, JUNE_30, sales=30)
    assert run(db, "new", report) == committed
    assert run(db, "old", report) != committed
    second_connection.run("ROLLBACK TRANSACTION")
    assert run(db, "old", report) == committed


@pytest.mark.parametrize(
    ("report", "old_rows"), [("StockOnDate", 0), ("StockTurnover", 0), ("StockSheet", 1), ("BestSellers", 1)]
)
def test_only_the_new_ones_all_show_goods_of_a_deleted_item(
    company: Company, db: Database, report: str, old_rows: int
) -> None:
    company.post("CENTRAL", 5, JUNE_1 - DAY, item="GONE")
    company.post("CENTRAL", -1, JUNE_1, item="GONE", sales=15)
    assert (len(run(db, "old", report)), len(run(db, "new", report))) == (old_rows, 1)


def test_one_item_number_with_a_letter_breaks_every_old_card(company: Company, db: Database) -> None:
    company.post("CENTRAL", 5, JUNE_1)
    assert run(db, "old", "ItemCard") == run(db, "new", "ItemCard")
    company.item("A-100")
    company.post("CENTRAL", 4, JUNE_1, item="A-100")
    for item in ("1001", "A-100"):
        with pytest.raises(pymssql.Error, match="onver"):
            run(db, "old", "ItemCard", item=item)
    assert [row["Balance"] for row in run(db, "new", "ItemCard")] == [5]
    assert [row["Balance"] for row in run(db, "new", "ItemCard", item="A-100")] == [4]


# The comparison itself.


LOADED = "INSERT INTO sim.LoadedCompany (ScaleName, Seed, FirstMonday, LastDate, FinishedAt) VALUES "


@pytest.fixture
def loaded(company: Company, db: Database) -> Company:
    """A few entries that pass for a loaded company."""
    db.run(f"{LOADED} ('tiny', 1, '20260406', '20260630', SYSUTCDATETIME())")
    company.post("CENTRAL", 10, JUNE_1)
    company.post("CENTRAL", -1, JUNE_30, sales=15)
    return company


def test_the_comparison_names_the_reports_that_differ(loaded: Company, db: Database) -> None:
    assert {row["RowsDifferent"] for row in db.rows("EXEC old.CompareReports")} == {0}
    loaded.post("CENTRAL", -2, dt.datetime(2026, 6, 30, 23, 59, 59), sales=30)
    different = {row["Report"] for row in db.rows("EXEC old.CompareReports") if row["RowsDifferent"]}
    # Of the other two, one looks at a day three weeks earlier and one has no last day.
    assert different == {"StockTurnover", "StockSheet", "BestSellers"}
    with pytest.raises(pymssql.Error, match="do not agree"):
        db.run("EXEC old.CompareReports @FailOnDifference = 1")


@pytest.mark.parametrize(
    "body",
    [
        "EXEC rpt.StockOnDate @OnDate; EXEC rpt.StockOnDate @OnDate;",
        "EXEC rpt.StockOnDate @OnDate; SELECT N'S001', N'', N'1001', N'', N'', 1, 1, 1;",
        "RETURN;",
    ],
    ids=["a row twice", "a row too many", "a row missing"],
)
def test_the_comparison_sees(loaded: Company, db: Database, body: str) -> None:
    db.run("BEGIN TRANSACTION")
    db.run(f"CREATE OR ALTER PROCEDURE old.StockOnDate @OnDate datetime AS {body}")
    [row] = db.rows("EXEC old.CompareReports @Report = N'StockOnDate'")
    db.run("ROLLBACK TRANSACTION")
    assert (row["RowsCompared"], row["RowsDifferent"] > 0) == (1, True)


def test_the_comparison_shows_the_run_it_made_itself(loaded: Company, db: Database) -> None:
    db.run("EXEC old.CompareReports @Report = N'StockTurnover'")
    # Called with another setting, a procedure gets a second plan, and the server keeps figures for each.
    db.run("SET CONCAT_NULL_YIELDS_NULL OFF; EXEC old.StockTurnover @FromDate = '20260601', @ToDate = '20260601'")
    one_day = db.value(
        "SELECT TOP (1) last_logical_reads FROM sys.dm_exec_procedure_stats"
        " WHERE database_id = DB_ID() AND object_id = OBJECT_ID(N'old.StockTurnover') ORDER BY last_execution_time DESC"
    )
    [row] = db.rows("SET CONCAT_NULL_YIELDS_NULL ON; EXEC old.CompareReports @Report = N'StockTurnover'")
    # Which of the two is larger is not certain: what earlier tests have deleted is read until the server clears it.
    assert row["OldReads"] != one_day


def test_the_comparison_needs_a_whole_company(company: Company, db: Database) -> None:
    with pytest.raises(pymssql.Error, match="no company to compare"):
        db.run("EXEC old.CompareReports")
    db.run(f"{LOADED} ('tiny', 1, '20260406', '20260630', NULL)")  # still loading, or stopped half way
    with pytest.raises(pymssql.Error, match="no company to compare"):
        db.run("EXEC old.CompareReports")


def test_the_comparison_refuses_a_report_it_does_not_know(loaded: Company, db: Database) -> None:
    with pytest.raises(pymssql.Error, match="no old-style report of that name"):
        db.run("EXEC old.CompareReports @Report = N'Weather'")
