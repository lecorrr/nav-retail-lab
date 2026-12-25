"""rpt.AbcXyz: what brings the money in, and what sells steadily."""

from __future__ import annotations

import datetime as dt
from collections import defaultdict
from decimal import Decimal
from math import sqrt
from typing import Any

import pymssql
import pytest
from conftest import SALE, Company, Database, Row
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st

LAST_DAY = dt.date(2026, 6, 28)
WEEKS = 10
FIRST_DAY = LAST_DAY - dt.timedelta(days=7 * WEEKS - 1)
DAY, WEEK = dt.timedelta(days=1), dt.timedelta(weeks=1)


@pytest.fixture
def shops(company: Company) -> Company:
    """Items 1001 to 1003 are toys, 2001 to 2003 are food."""
    company.location("S001")
    company.location("S002")
    for item, category in (("1002", "TOYS"), ("1003", "TOYS"), ("2001", "FOOD"), ("2002", "FOOD"), ("2003", "FOOD")):
        company.item(item, category=category)
    return company


def sell_weekly(  # noqa: PLR0913 - weeks of trade
    company: Company, item: str, pieces: list[int], *, store: str = "S001", stock: int = 1000, first_week: int = 0
) -> None:
    """Brings the goods in on the first day of these weeks, and sells so many in each of them."""
    start = FIRST_DAY + first_week * WEEK
    company.post(store, stock, start, item=item, cost=0)
    for number, quantity in enumerate(pieces):
        if quantity:
            company.post(store, -quantity, start + number * WEEK + 2 * DAY, item=item, cost=0, sales=quantity)


def classes(db: Database, options: str = "") -> dict[str, Row]:
    rows = db.rows(f"EXEC rpt.AbcXyz %s, @Weeks = {WEEKS}{options}", LAST_DAY)
    return {row["ItemNo"]: row for row in rows}


def abc(db: Database, options: str = "") -> dict[str, str]:
    return {item: row["Abc"] for item, row in classes(db, options).items()}


def variation(db: Database, item: str, options: str = "") -> tuple[Any, ...]:
    row = classes(db, options)[item]
    return row["Xyz"], row["VariationPercent"], row["Weeks"]


def test_a_makes_eighty_percent_and_b_the_next_fifteen(shops: Company, db: Database) -> None:
    for item, sales in {"1001": 5, "1002": 50, "1003": 10, "2001": 30, "2002": 4, "2003": 1}.items():
        shops.post("S001", -1, LAST_DAY, item=item, sales=sales)
    report = classes(db)
    assert {item: (row["Abc"], row["SharePercent"], row["UpToHerePercent"]) for item, row in report.items()} == {
        "1002": ("A", 50, 50),
        "2001": ("A", 30, 80),
        "1003": ("B", 10, 90),
        "1001": ("B", 5, 95),
        "2002": ("C", 4, 99),
        "2003": ("C", 1, 100),
    }
    assert list(report) == ["1002", "2001", "1003", "1001", "2002", "2003"]


def test_the_item_that_crosses_the_line_still_belongs_to_the_class(shops: Company, db: Database) -> None:
    for item, sales in {"1001": 70, "1002": 24, "1003": 5, "2001": 1}.items():
        shops.post("S001", -1, LAST_DAY, item=item, sales=sales)
    assert abc(db) == {"1001": "A", "1002": "A", "1003": "B", "2001": "C"}


def test_what_was_in_stock_and_sold_nothing(shops: Company, db: Database) -> None:
    shops.post("S001", 5, FIRST_DAY, item="1001")
    shops.post("S001", -1, LAST_DAY, item="1002", sales=10)
    shops.post("S001", 1, LAST_DAY, item="1002", entry_type=SALE, sales=-10)
    shops.post("S001", -1, LAST_DAY, item="1003", sales=10)
    shops.post("S001", -1, FIRST_DAY - DAY, item="2001", sales=10)  # before the period, and stock is wrong anyway
    report = classes(db)
    assert {item: (row["Abc"], row["Xyz"]) for item, row in report.items()} == {
        "1003": ("A", ""),
        "1001": ("N", ""),
        "2001": ("N", ""),
    }
    assert report["1001"]["StockValue"] == 50


def test_by_margin_what_sells_at_a_loss_is_last(shops: Company, db: Database) -> None:
    for item, sales, cost in (("1001", 100, 120), ("1002", 50, 10), ("1003", 40, 38)):
        shops.post("S001", -1, LAST_DAY, item=item, sales=sales, cost=-cost)
    assert abc(db) == {"1001": "A", "1002": "A", "1003": "A"}
    report = classes(db, ", @By = 'margin'")
    assert {item: (row["Abc"], row["MarginAmount"], row["SharePercent"]) for item, row in report.items()} == {
        "1002": ("A", 40, Decimal("95.24")),
        "1003": ("C", 2, Decimal("4.76")),
        "1001": ("C", -20, 0),
    }


@pytest.mark.parametrize(
    ("pieces", "expected"),
    [([4], ("X", 0, 10)), ([3, 5], ("X", 25, 10)), ([2, 6], ("Y", 50, 10)), ([1, 7], ("Z", 75, 10))],
)
def test_how_steady_an_item_sells(shops: Company, db: Database, pieces: list[int], expected: tuple[Any, ...]) -> None:
    sell_weekly(shops, "1001", (pieces * WEEKS)[:WEEKS])
    assert variation(db, "1001") == expected
    assert classes(db)["1001"]["WeeklyQty"] == 4
    assert variation(db, "1001", ", @XUpTo = 80, @YUpTo = 90")[0] == "X"


def test_a_season_makes_nothing_unsteady(shops: Company, db: Database) -> None:
    december = [2, 2, 2, 2, 2, 2, 2, 4, 6, 6]
    sell_weekly(shops, "1001", december)
    # On its own it looks as unsteady as anything else that sells three times as much at the end.
    assert variation(db, "1001")[0] == "Z"
    sell_weekly(shops, "2001", [3] * WEEKS)
    assert variation(db, "1001")[0] == "Z"
    # The other toys sell the same way, some more and some less.
    sell_weekly(shops, "1002", [10 * pieces for pieces in december])
    sell_weekly(shops, "1003", december, store="S002")
    assert variation(db, "1001") == ("X", 0, WEEKS)
    assert variation(db, "1002") == ("X", 0, WEEKS)
    assert variation(db, "2001") == ("X", 0, WEEKS)
    # A single store is judged by the season of the chain.
    assert variation(db, "1001", ", @LocationCode = 'S001'") == ("X", 0, WEEKS)


def test_weeks_without_goods_do_not_count(shops: Company, db: Database) -> None:
    sell_weekly(shops, "1001", [4] * 8, first_week=2)
    sell_weekly(shops, "1002", [4, 4, 4], stock=12)
    sell_weekly(shops, "1002", [4] * 5, first_week=5)
    assert variation(db, "1001") == ("X", 0, 8)
    assert variation(db, "1002") == ("X", 0, 8)
    # Two weeks in which it was there and nobody wanted it do.
    sell_weekly(shops, "1003", [4, 4, 4, 0, 0, 4, 4, 4, 4, 4])
    assert variation(db, "1003") == ("Y", 50, WEEKS)


def test_a_new_item_has_no_class_yet(shops: Company, db: Database) -> None:
    sell_weekly(shops, "1001", [4] * 7, first_week=3)
    assert variation(db, "1001") == ("", 0, 7)


def test_one_store_and_one_category(shops: Company, db: Database) -> None:
    sell_weekly(shops, "1001", [4] * WEEKS)
    sell_weekly(shops, "1001", [1, 7] * 5, store="S002")
    sell_weekly(shops, "2001", [1] * WEEKS, store="S002")
    assert variation(db, "1001", ", @LocationCode = 'S001'") == ("X", 0, WEEKS)
    assert variation(db, "1001", ", @LocationCode = 'S002'") == ("Z", 75, WEEKS)
    assert set(classes(db, ", @LocationCode = 'S001'")) == {"1001"}
    only_food = classes(db, ", @ItemCategoryCode = 'FOOD'")
    assert {item: (row["Abc"], row["SharePercent"]) for item, row in only_food.items()} == {"2001": ("A", 100)}


def test_what_comes_after_the_last_day_does_not_count(shops: Company, db: Database) -> None:
    sell_weekly(shops, "1001", [4] * WEEKS)
    shops.post("S001", 9, LAST_DAY + dt.timedelta(days=1))
    shops.post("S001", -2, LAST_DAY + dt.timedelta(days=1), sales=50)
    row = classes(db)["1001"]
    assert (row["SoldQty"], row["StockValue"], row["Xyz"]) == (4 * WEEKS, 0, "X")


def test_the_classes_at_a_glance(shops: Company, db: Database) -> None:
    sell_weekly(shops, "1001", [9] * WEEKS)
    sell_weekly(shops, "2001", [1] * WEEKS)
    shops.post("S001", 5, FIRST_DAY, item="1003", cost=60)
    shops.post("S001", 1, FIRST_DAY, item="2001", cost=20)
    matrix = db.rows(f"EXEC rpt.AbcXyzMatrix %s, @Weeks = {WEEKS}", LAST_DAY)
    assert [(row["Abc"], row["Xyz"], row["Items"], row["SalesPercent"], row["StockPercent"]) for row in matrix] == [
        ("A", "X", 1, 90, 0),
        ("B", "X", 1, 10, 25),
        ("N", "", 1, 0, 75),
    ]


@pytest.mark.parametrize(
    ("arguments", "message"),
    [
        ("NULL", "Give the day"),
        ("'20260628', @Weeks = 7", "8 to 104 weeks"),
        ("'20260628', @By = 'weight'", "by sales or by margin"),
    ],
)
def test_a_question_that_makes_no_sense(db: Database, arguments: str, message: str) -> None:
    for report in ("AbcXyz", "AbcXyzMatrix"):
        with pytest.raises(pymssql.Error, match=message):
            db.run(f"EXEC rpt.{report} {arguments}")


# What came in and what was sold, by store, item, week, and in or out.
TRADE = st.lists(
    st.tuples(
        st.sampled_from(["S001", "S002"]),
        st.sampled_from(["1001", "1002", "2001"]),
        st.integers(-1, WEEKS - 1),  # the week before the first one, too
        st.booleans(),
        st.integers(1, 12),
    ),
    max_size=30,
)


@settings(max_examples=30, deadline=None, suppress_health_check=[HealthCheck.function_scoped_fixture])
@given(trade=TRADE, store=st.sampled_from([None, "S001"]))
def test_the_variation_is_what_a_calculation_by_hand_gives(
    shops: Company, db: Database, trade: list[tuple[str, str, int, bool, int]], store: str | None
) -> None:
    shops.forget_movements()
    stock: dict[tuple[str, str], int] = defaultdict(int)
    sold: dict[tuple[str, str, int], int] = defaultdict(int)
    there: set[tuple[str, str, int]] = set()  # weeks with something to sell
    trade = sorted(trade, key=lambda movement: (movement[2], movement[3]))
    for week in range(-1, WEEKS):
        there |= {(place, item, week) for (place, item), left in stock.items() if left}
        for place, item, _, is_sale, wanted in (movement for movement in trade if movement[2] == week):
            pieces = min(wanted, stock[place, item]) if is_sale else wanted
            if pieces:
                shops.post(place, -pieces if is_sale else pieces, FIRST_DAY + week * WEEK + is_sale * DAY, item=item)
                stock[place, item] += -pieces if is_sale else pieces
                sold[place, item, week] += pieces if is_sale else 0
                there.add((place, item, week))
    weeks = range(WEEKS)
    sellers = {(place, item) for place, item in stock if any(sold[place, item, week] for week in weeks)}

    def history(item: str, places: set[str]) -> dict[int, int]:
        """Pieces sold in each week in which one of the places had the item."""
        those = [place for place in places if (place, item) in sellers]
        return {
            week: sum(sold[place, item, week] for place in those)
            for week in weeks
            if any((place, item, week) in there for place in those)
        }

    chain = {item: history(item, {"S001", "S002"}) for item in ("1001", "1002", "2001")}
    average = {item: sum(h.values()) / len(h) if h else 0 for item, h in chain.items()}
    report = classes(db, f", @LocationCode = '{store}'" if store else "")
    for item in chain:
        mine = history(item, {store} if store else {"S001", "S002"})
        if not mine:
            continue
        others = [other for other in chain if other != item and other[0] == item[0]]
        season = {}
        for week in mine:
            usual = sum(average[other] for other in others if week in chain[other])
            season[week] = sum(chain[other].get(week, 0) for other in others) / usual if usual else 1.0
        total = sum(mine.values())
        scale = total / sum(season.values()) if sum(season.values()) else 0
        expected = {week: season[week] * scale if scale else total / len(mine) for week in mine}
        spread = sqrt(sum((mine[week] - expected[week]) ** 2 for week in mine) / len(mine))
        assert report[item]["Weeks"] == len(mine)
        assert float(report[item]["VariationPercent"]) == pytest.approx(100 * spread * len(mine) / total, abs=0.06)
