"""The reports against small ledgers worked out by hand."""

from __future__ import annotations

import datetime as dt
from decimal import Decimal

import pymssql
import pytest
from conftest import SALE, TRANSFER, Company, Database, Row

JUNE_1 = dt.date(2026, 6, 1)
SHORTAGE = 3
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


def test_value_that_is_left_without_goods_is_listed(company: Company, db: Database) -> None:
    company.post("CENTRAL", 3, JUNE_1, cost=30)
    company.post("CENTRAL", -3, JUNE_1, cost=-29)
    [row] = stock(db, JUNE_1)
    assert (row["Quantity"], row["CostAmount"], row["UnitCost"]) == (0, 1, None)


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


def test_the_stock_sheet_adds_up(company: Company, db: Database) -> None:
    company.location("S001")
    company.post("CENTRAL", 100, JUNE_1 - DAY, cost=1000)
    company.post("CENTRAL", 50, JUNE_1, cost=600)
    company.post("CENTRAL", -30, JUNE_1 + DAY, cost=-320, entry_type=TRANSFER)
    company.post("S001", 30, JUNE_1 + 2 * DAY, cost=320, entry_type=TRANSFER)
    company.post("S001", -12, JUNE_1 + 3 * DAY, cost=-128, sales=200)
    company.post("S001", 1, JUNE_1 + 4 * DAY, cost=11, sales=-17, entry_type=SALE)  # brought back
    company.post("S001", -2, JUNE_1 + 9 * DAY, cost=-22, entry_type=SHORTAGE)  # on the last day
    company.post("S001", -1, JUNE_1 + 10 * DAY, cost=-11)  # the day after
    sheet = db.rows("EXEC rpt.StockSheet @FromDate = '20260601', @ToDate = '20260610'")
    figures = ("OpeningQty", "PurchasedQty", "SoldQty", "TransferredQty", "AdjustedQty", "ClosingQty")
    assert {row["LocationCode"]: tuple(row[name] for name in figures) for row in sheet} == {
        "CENTRAL": (100, 50, 0, -30, 0, 120),
        "S001": (0, 0, 11, 30, -2, 17),
    }
    assert [(row["OpeningCost"], row["ClosingCost"]) for row in sheet] == [(1000, 1280), (0, 181)]


def test_the_stock_sheet_leaves_out_goods_that_were_never_there(company: Company, db: Database) -> None:
    company.item("1002")
    company.post("CENTRAL", 5, JUNE_1 - 2 * DAY)
    company.post("CENTRAL", 5, JUNE_1 - 2 * DAY, item="1002")
    company.post("CENTRAL", -5, JUNE_1 - DAY, item="1002")  # gone before the period
    company.post("S001", 5, JUNE_1 + DAY)  # not there yet
    sheet = db.rows("EXEC rpt.StockSheet @FromDate = '20260601', @ToDate = '20260601'")
    assert [(row["LocationCode"], row["ItemNo"], row["ClosingQty"]) for row in sheet] == [("CENTRAL", "1001", 5)]


def test_the_stock_sheet_shows_value_that_is_left_without_goods(company: Company, db: Database) -> None:
    company.post("S001", 2, JUNE_1 - 2 * DAY, cost=20)
    company.post("S001", -2, JUNE_1 - DAY, cost=-19)
    company.post("S002", -1, JUNE_1, cost=-10)  # sold, and brought back at another cost
    company.post("S002", 1, JUNE_1, cost=12, entry_type=SALE)
    sheet = db.rows("EXEC rpt.StockSheet @FromDate = '20260601', @ToDate = '20260601'")
    assert [(row["LocationCode"], row["ClosingQty"], row["OpeningCost"], row["ClosingCost"]) for row in sheet] == [
        ("S001", 0, 1, 1),
        ("S002", 0, 0, 2),
    ]


def test_the_card_names_every_kind_of_movement(company: Company, db: Database) -> None:
    for entry_type in range(6):
        company.post("CENTRAL", 1, JUNE_1, entry_type=entry_type)
    card = db.rows("EXEC rpt.ItemCard @ItemNo = N'1001'")
    assert [row["EntryType"] for row in card] == ["purchase", "sale", "surplus", "shortage", "transfer", "other"]


def test_the_card_shows_what_was_left_after_each_movement(company: Company, db: Database) -> None:
    company.post("CENTRAL", 10, JUNE_1)
    company.post("S001", 4, JUNE_1)
    company.post("CENTRAL", 5, JUNE_1 + 2 * DAY)
    company.post("CENTRAL", -3, JUNE_1 + DAY)  # posted later for an earlier day
    company.post("CENTRAL", -1, JUNE_1 + DAY)
    card = db.rows("EXEC rpt.ItemCard @ItemNo = N'1001'")
    assert [(row["LocationCode"], row["EntryNo"], row["Quantity"], row["Balance"]) for row in card] == [
        ("CENTRAL", 1, 10, 10),
        ("CENTRAL", 4, -3, 7),
        ("CENTRAL", 5, -1, 6),
        ("CENTRAL", 3, 5, 11),
        ("S001", 2, 4, 4),
    ]


def test_the_balance_on_a_card_starts_before_the_period(company: Company, db: Database) -> None:
    company.post("CENTRAL", 10, JUNE_1 - DAY)
    company.post("CENTRAL", -3, JUNE_1)
    company.post("CENTRAL", -1, JUNE_1 + DAY)
    company.post("S001", 9, JUNE_1)
    [row] = db.rows(
        "EXEC rpt.ItemCard @ItemNo = N'1001', @LocationCode = N'CENTRAL', @FromDate = '20260601', @ToDate = '20260601'"
    )
    assert (row["EntryType"], row["DocumentNo"], row["Balance"]) == ("sale", "DOC2", 7)


def test_equal_sales_share_a_place(company: Company, db: Database) -> None:
    for item, units, sales in (("1001", 3, 300), ("1002", 1, 100), ("1003", 9, 300), ("1004", 5, 50)):
        if item != "1001":
            company.item(item)
        company.post("S001", -units, JUNE_1, item=item, sales=sales)
    company.post("S002", -1, JUNE_1, item="1002", sales=80)
    company.post("S001", 50, JUNE_1, item="1002")  # a purchase
    best = db.rows("EXEC rpt.BestSellers @FromDate = '20260601', @ToDate = '20260601', @Places = 3")
    assert [(row["LocationCode"], row["Place"], row["ItemNo"], row["SharePercent"]) for row in best] == [
        ("S001", 1, "1001", 40),
        ("S001", 1, "1003", 40),
        ("S001", 3, "1002", Decimal("13.33")),
        ("S002", 1, "1002", 100),
    ]


@pytest.mark.parametrize("report", ["StockTurnover", "StockSheet", "BestSellers"])
@pytest.mark.parametrize("period", ["NULL, '20260601'", "'20260601', NULL", "'20260602', '20260601'"])
def test_a_period_that_makes_no_sense_is_refused(db: Database, report: str, period: str) -> None:
    with pytest.raises(pymssql.Error, match="Give a period"):
        db.run(f"EXEC rpt.{report} {period}")


@pytest.mark.parametrize(
    ("call", "message"),
    [
        ("rpt.StockOnDate @OnDate = NULL", "Give the day"),
        ("rpt.ItemCard @ItemNo = NULL", "Give the item"),
        ("rpt.BestSellers @FromDate = '20260601', @ToDate = '20260601', @Places = 0", "one place at least"),
    ],
)
def test_what_a_report_needs_is_asked_for(db: Database, call: str, message: str) -> None:
    with pytest.raises(pymssql.Error, match=message):
        db.run(f"EXEC {call}")
