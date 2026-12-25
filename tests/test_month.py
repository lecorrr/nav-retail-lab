"""The figures of a month: for which days they are, and that they are all from one moment."""

from __future__ import annotations

import datetime as dt
from decimal import Decimal
from typing import Any

import pytest
from conftest import Company, Database, Row
from figures import Figures, Month, NothingSold, periods, read

NOVEMBER, OCTOBER = Month(2026, 11), Month(2026, 10)
SHOP_VIEWS = ("category", "store", "item")


# The days


def test_months_go_over_the_turn_of_a_year() -> None:
    january = Month.parse("2027-01")
    assert (january.first, january.last, str(january.before)) == (dt.date(2027, 1, 1), dt.date(2027, 1, 31), "2026-12")
    assert Month(2028, 2).last == dt.date(2028, 2, 29)
    assert Month(2026, 2).before == Month(2026, 1)


def test_the_first_days_of_a_month_are_compared_with_as_many_of_the_other() -> None:
    now, before = periods(Month(2026, 12), NOVEMBER, dt.date(2026, 12, 20))
    assert (now.first, now.last) == (dt.date(2026, 12, 1), dt.date(2026, 12, 20))
    assert (before.first, before.last) == (dt.date(2026, 11, 1), dt.date(2026, 11, 20))


@pytest.mark.parametrize(
    ("last_sale", "days", "days_before"),
    [
        (dt.date(2026, 3, 1), 1, 1),
        (dt.date(2026, 3, 30), 30, 28),  # February has no more
        (dt.date(2026, 3, 31), 31, 28),
        (dt.date(2026, 7, 15), 31, 28),
    ],
)
def test_the_periods_of_march(last_sale: dt.date, days: int, days_before: int) -> None:
    now, before = periods(Month(2026, 3), Month(2026, 2), last_sale)
    assert (now.days, before.days, now.is_whole) == (days, days_before, days == 31)


@pytest.mark.parametrize("last_sale", [None, dt.date(2026, 2, 28)])
def test_there_is_no_report_on_a_month_ahead(last_sale: dt.date | None) -> None:
    with pytest.raises(NothingSold):
        periods(Month(2026, 3), Month(2026, 2), last_sale)


# The reports


def test_every_figure_is_from_the_same_moment(company: Company, db: Database, second_connection: Database) -> None:
    """A sale is posted right after the first report. None of the reports may have it, and those of the next run do."""
    company.insert("Location", {"Code": "S001"})
    db.run("EXEC sim.CreateAccounts")
    company.post("S001", 10, NOVEMBER.first)
    company.post("S001", -2, NOVEMBER.last, sales=50)

    def ask(statement: str, *values: Any) -> list[Row]:
        answer = second_connection.rows(statement, *values)
        if statement.startswith("EXEC rpt.MarginChange") and values[-1] == "category":
            company.post("S001", -5, NOVEMBER.last, sales=125)
        return answer

    def stock(figures: Figures) -> list[Decimal]:
        return [
            sum((row["CostAmount"] for row in figures.aged["store"]), Decimal(0)),
            sum((row["StockValue"] for row in figures.accounts), Decimal(0)),
            sum((row["StockValue"] for row in figures.classes), Decimal(0)),
        ]

    before = read(ask, NOVEMBER, OCTOBER)
    assert stock(before) == [80, 80, 80]
    assert [before.margin[by][0]["SalesNow"] for by in SHOP_VIEWS] == [50, 50, 50]
    after = read(second_connection.rows, NOVEMBER, OCTOBER)
    assert stock(after) == [30, 30, 30]
    assert [after.margin[by][0]["SalesNow"] for by in SHOP_VIEWS] == [175, 175, 175]


def test_stock_and_classes_are_those_of_the_last_day_with_sales(company: Company, db: Database) -> None:
    """A delivery that is dated after the last sale belongs to days that nobody has sold on yet."""
    company.insert("Location", {"Code": "S001"})
    db.run("EXEC sim.CreateAccounts")
    company.post("S001", 10, OCTOBER.first)
    company.post("S001", -2, NOVEMBER.first, sales=50)
    company.post("S001", 7, NOVEMBER.first + dt.timedelta(days=3))
    figures = read(db.rows, NOVEMBER, OCTOBER)
    assert (figures.now.last, figures.before.last) == (NOVEMBER.first, OCTOBER.first)
    assert [row["CostAmount"] for row in figures.aged["store"]] == [80]
    assert [row["StockValue"] for row in figures.classes] == [80]
