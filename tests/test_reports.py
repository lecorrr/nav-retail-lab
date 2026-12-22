"""rpt.StockOnDate and rpt.StockTurnover against small ledgers worked out by hand."""

from __future__ import annotations

import datetime as dt
from decimal import Decimal

import pymssql
import pytest
from conftest import TRANSFER, Company, Database, Row

JUNE_1 = dt.date(2026, 6, 1)
DAY = dt.timedelta(days=1)


def stock(db: Database, on: dt.date, **filters: str) -> list[Row]:
    options = "".join(f", @{name} = N'{value}'" for name, value in filters.items())
    return db.rows(f"EXEC rpt.StockOnDate @OnDate = %s{options}", on.isoformat())


def turnover(db: Database, first: dt.date, last: dt.date, **filters: str) -> dict[str, Row]:
    options = "".join(f", @{name} = N'{value}'" for name, value in filters.items())
    rows = db.rows(f"EXEC rpt.StockTurnover @FromDate = %s, @ToDate = %s{options}", first.isoformat(), last.isoformat())
    return {row["ItemCategoryCode"]: row for row in rows}


def test_stock_is_what_was_there_at_the_end_of_the_day(company: Company, db: Database) -> None:
    company.location("S001")
    company.post("S001", 10, JUNE_1, cost=250)
    company.post("S001", -4, JUNE_1 + DAY, cost=-100)
    company.post("S001", -1, JUNE_1 + 2 * DAY, cost=-25)
    [row] = stock(db, JUNE_1 + DAY)
    assert (row["Quantity"], row["CostAmount"], row["UnitCost"]) == (6, 150, 25)
    assert (row["LocationName"], row["ItemDescription"]) == ("Location S001", "Item 1001")
    assert stock(db, JUNE_1 - DAY) == []


def test_a_closing_date_belongs_to_its_day(company: Company, db: Database) -> None:
    # Navision's closing dates are the last second of the day, so "<= day" would miss them.
    company.post("CENTRAL", 3, dt.datetime(2025, 12, 31, 23, 59, 59))
    [row] = stock(db, dt.date(2025, 12, 31))
    assert row["Quantity"] == 3


def test_an_item_sold_out_is_not_listed(company: Company, db: Database) -> None:
    company.post("CENTRAL", 3, JUNE_1)
    company.post("CENTRAL", -3, JUNE_1)
    assert stock(db, JUNE_1) == []


def test_stock_can_be_narrowed_to_a_location_and_a_category(company: Company, db: Database) -> None:
    company.item("1002", category="FOOD")
    for location in ("CENTRAL", "S001"):
        company.post(location, 5, JUNE_1)
        company.post(location, 7, JUNE_1, item="1002")
    [row] = stock(db, JUNE_1, LocationCode="S001", ItemCategoryCode="FOOD")
    assert (row["LocationCode"], row["ItemNo"], row["Quantity"]) == ("S001", "1002", 7)


def test_goods_of_a_deleted_item_stay_in_the_report(company: Company, db: Database) -> None:
    company.post("CENTRAL", 5, JUNE_1, item="GONE")
    [row] = stock(db, JUNE_1)
    assert (row["ItemNo"], row["ItemDescription"], row["Quantity"]) == ("GONE", None, 5)


def test_turnover_uses_the_average_of_every_day(company: Company, db: Database) -> None:
    # 1000 in stock for the first 4 days of 10, 400 for the other 6: 6400 / 10 = 640 on average.
    # The average of the two ends would say 700.
    company.post("CENTRAL", 100, JUNE_1 - 30 * DAY, cost=1000)
    company.post("CENTRAL", -60, JUNE_1 + 4 * DAY, cost=-600, sales=900)
    row = turnover(db, JUNE_1, JUNE_1 + 9 * DAY)["TOYS"]
    assert (row["OpeningValue"], row["ClosingValue"], row["AverageValue"]) == (1000, 400, 640)
    assert (row["CostOfGoodsSold"], row["SalesAmount"]) == (600, 900)
    assert row["MarginPercent"] == Decimal("33.3")
    assert row["TurnsPerYear"] == Decimal("34.22")  # 600 / 640 * 365 / 10
    assert row["DaysOfStock"] == Decimal("10.7")  # 640 / (600 / 10)


def test_moving_goods_is_not_selling_them(company: Company, db: Database) -> None:
    company.post("CENTRAL", 10, JUNE_1 - DAY, cost=100)
    company.post("CENTRAL", -10, JUNE_1, cost=-100, entry_type=TRANSFER)
    company.post("S001", 10, JUNE_1, cost=100, entry_type=TRANSFER)
    row = turnover(db, JUNE_1, JUNE_1)["TOYS"]
    assert (row["CostOfGoodsSold"], row["AverageValue"], row["DaysOfStock"]) == (0, 100, None)
    assert turnover(db, JUNE_1, JUNE_1, LocationCode="S001")["TOYS"]["OpeningValue"] == 0


@pytest.mark.parametrize("period", ["NULL, '20260601'", "'20260601', NULL", "'20260602', '20260601'"])
def test_a_period_that_makes_no_sense_is_refused(db: Database, period: str) -> None:
    with pytest.raises(pymssql.Error, match="Give a period"):
        db.run(f"EXEC rpt.StockTurnover {period}")


def test_the_day_is_required(db: Database) -> None:
    with pytest.raises(pymssql.Error, match="Give the day"):
        db.run("EXEC rpt.StockOnDate @OnDate = NULL")
