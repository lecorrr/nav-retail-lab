"""rpt.MarginChange: what the price, the cost and the quantity did to the margin."""

from __future__ import annotations

import datetime as dt
from collections import defaultdict
from decimal import Decimal
from typing import Any

import pymssql
import pytest
from conftest import SALE, Company, Database, Row
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st

MAY, JUNE = dt.date(2026, 5, 10), dt.date(2026, 6, 10)
EFFECTS = ("PriceEffect", "CostEffect", "QuantityEffect", "NewGoods", "GoneGoods")


@pytest.fixture
def shops(company: Company, db: Database) -> Company:
    company.location("S001")
    company.location("S002")
    company.item("2001", category="FOOD")
    for code, name in (("TOYS", "Іграшки"), ("FOOD", "Їжа")):
        company.insert("Item Category", {"Code": code, "Description": name})
    return company


def sell(  # noqa: PLR0913 - a sale
    company: Company, store: str, pieces: int, on: dt.date, *, price: int | Decimal, cost: int, item: str = "1001"
) -> None:
    company.post(store, -pieces, on, item=item, entry_type=SALE, cost=-pieces * cost, sales=pieces * price)


def change(db: Database, by: str = "item", store: str | None = None, first: str = "2026-06-01") -> dict[str, Row]:
    rows = db.rows("EXEC rpt.MarginChange %s, '20260630', @LocationCode = %s, @By = %s", first, store, by)
    for row in rows:
        assert sum(row[effect] for effect in EFFECTS) == row["Change"] == row["MarginNow"] - row["MarginBefore"]
    return {row["Code"]: row for row in rows}


def effects(row: Row) -> tuple[Any, ...]:
    return tuple(row[effect] for effect in EFFECTS)


def test_price_cost_and_quantity(shops: Company, db: Database) -> None:
    sell(shops, "S001", 10, MAY, price=20, cost=12)
    sell(shops, "S001", 8, JUNE, price=25, cost=13)
    row = change(db)["1001"]
    assert (row["SalesBefore"], row["MarginBefore"], row["MarginPercentBefore"]) == (200, 80, 40)
    assert (row["SalesNow"], row["MarginNow"], row["MarginPercentNow"]) == (200, 96, 48)
    # 8 pieces at 5 more each, 8 pieces that cost 1 more each, and 2 fewer that would have brought 8 each.
    assert effects(row) == (40, -8, -16, 0, 0)


def test_goods_of_one_period_only(shops: Company, db: Database) -> None:
    sell(shops, "S001", 10, MAY, price=20, cost=12)
    sell(shops, "S001", 3, JUNE, price=30, cost=20, item="2001")
    report = change(db)
    assert effects(report["1001"]) == (0, 0, 0, 0, -80)
    assert effects(report["2001"]) == (0, 0, 0, 30, 0)


def test_a_store_that_did_not_sell_it_before_is_compared_with_the_chain(shops: Company, db: Database) -> None:
    sell(shops, "S001", 6, MAY, price=20, cost=12)
    sell(shops, "S001", 4, MAY, price=25, cost=12)
    sell(shops, "S002", 5, JUNE, price=23, cost=12)
    report = change(db, by="store")
    # The chain sold it at 22 on average. S002 took one more for each, and sold five instead of none.
    assert effects(report["S002"]) == (5, 0, 50, 0, 0)
    assert effects(report["S001"]) == (0, 0, -100, 0, 0)
    assert effects(change(db, by="store", store="S002")["S002"]) == (5, 0, 50, 0, 0)
    assert set(change(db, by="store", store="S002")) == {"S002"}


def test_a_store_that_only_took_something_back_before(shops: Company, db: Database) -> None:
    sell(shops, "S001", 10, MAY, price=22, cost=12)
    sell(shops, "S002", -1, MAY, price=4, cost=12)
    sell(shops, "S002", 5, JUNE, price=25, cost=12)
    # That says nothing about its prices. The chain took 216 for nine pieces, which is 24 for each.
    assert effects(change(db, by="store")["S002"]) == (5, 0, 52, 0, 0)


def test_what_a_customer_brings_back_is_taken_off(shops: Company, db: Database) -> None:
    sell(shops, "S001", 5, MAY, price=20, cost=12)
    sell(shops, "S001", 5, JUNE, price=20, cost=12)
    sell(shops, "S001", -1, JUNE, price=20, cost=12)
    assert effects(change(db)["1001"]) == (0, 0, -8, 0, 0)


def test_only_sales_count(shops: Company, db: Database) -> None:
    shops.post("CENTRAL", 10, JUNE)
    assert change(db) == {}


def test_every_view_has_the_same_total(shops: Company, db: Database) -> None:
    for store, item, before, now in (("S001", "1001", 4, 7), ("S002", "1001", 3, 1), ("S001", "2001", 0, 9)):
        sell(shops, store, before, MAY, price=30, cost=17, item=item)
        sell(shops, store, now, JUNE, price=31, cost=16, item=item)
    views = [change(db, by=by) for by in ("item", "category", "store")]
    assert [set(view) for view in views] == [{"1001", "2001"}, {"TOYS", "FOOD"}, {"S001", "S002"}]
    assert views[1]["TOYS"]["Name"] == "Іграшки"
    # Three pieces for a hundred leave a fraction of a kopeck in every store.
    for store in ("S001", "S002"):
        shops.post(store, -3, MAY, sales=100, cost=-50)
        shops.post(store, -1, JUNE, sales=40, cost=-10)
    views = [change(db, by=by) for by in ("item", "category", "store")]
    totals = [[sum(row[name] for row in view.values()) for name in ("Change", *EFFECTS)] for view in views]
    assert totals[0] == totals[1] == totals[2]


@pytest.mark.parametrize(
    ("first", "last", "compared_with"),
    [
        ("2026-06-01", "2026-06-30", ("2026-05-01", "2026-05-31")),
        ("2026-04-01", "2026-06-30", ("2026-01-01", "2026-03-31")),
        ("2026-06-02", "2026-06-30", ("2026-05-04", "2026-06-01")),
        ("2026-06-01", "2026-06-29", ("2026-05-03", "2026-05-31")),
    ],
)
def test_the_period_before(shops: Company, db: Database, first: str, last: str, compared_with: tuple[str, str]) -> None:
    """Whole months are compared with as many whole months, anything else with as many days."""
    first_day, last_day = (dt.date.fromisoformat(day) for day in compared_with)
    day = dt.timedelta(days=1)
    for pieces, on in ((1000, first_day - day), (1, first_day), (10, last_day), (100, last_day + day)):
        sell(shops, "S001", pieces, on, price=2, cost=1)
    [row] = db.rows("EXEC rpt.MarginChange %s, %s", first, last)
    assert row["MarginBefore"] == 11


def test_a_period_of_ones_own_choice(shops: Company, db: Database) -> None:
    sell(shops, "S001", 5, dt.date(2025, 6, 30), price=20, cost=12)
    sell(shops, "S001", 5, JUNE, price=21, cost=12)
    [row] = db.rows(
        "EXEC rpt.MarginChange '20260601', '20260630', @BeforeFromDate = '20250601', @BeforeToDate = '20250630'"
    )
    assert effects(row) == (5, 0, 0, 0, 0)


@pytest.mark.parametrize(
    ("arguments", "message"),
    [
        ("'20260630', '20260601'", "first day is not after"),
        ("NULL, '20260601'", "first day is not after"),
        ("'20260601', '20260630', @BeforeFromDate = '20260501'", "first day is not after"),
        ("'20260601', '20260630', @By = 'colour'", "by category, by store or by item"),
    ],
)
def test_a_question_that_makes_no_sense(db: Database, arguments: str, message: str) -> None:
    with pytest.raises(pymssql.Error, match=message):
        db.run(f"EXEC rpt.MarginChange {arguments}")


SALES = st.lists(
    st.tuples(
        st.sampled_from(["S001", "S002"]),
        st.sampled_from(["1001", "2001"]),
        st.booleans(),  # before or now
        st.integers(-2, 9),
        st.sampled_from([Decimal("9.99"), Decimal("20.00"), Decimal("33.33")]),
        st.integers(3, 25),
    ),
    max_size=10,
)


@settings(max_examples=30, deadline=None, suppress_health_check=[HealthCheck.function_scoped_fixture])
@given(sales=SALES)
def test_the_effects_are_what_a_calculation_by_hand_gives(
    shops: Company, db: Database, sales: list[tuple[str, str, bool, int, Decimal, int]]
) -> None:
    shops.forget_movements()
    sold: dict[tuple[str, str], list[Decimal]] = defaultdict(lambda: [Decimal(0)] * 6)
    for store, item, is_now, pieces, price, cost in sales:
        sell(shops, store, pieces, JUNE if is_now else MAY, price=price, cost=cost, item=item)
        for position, value in enumerate((Decimal(pieces), pieces * price, Decimal(pieces * cost))):
            sold[store, item][position + 3 * is_now] += value
    expected: dict[str, list[Decimal]] = defaultdict(lambda: [Decimal(0)] * 5)
    for (store, item), (qty, amount, cost_amount, qty_now, amount_now, cost_now) in sold.items():
        chain = [sum((figures[n] for (_, i), figures in sold.items() if i == item), Decimal(0)) for n in range(6)]
        difference = (amount_now - cost_now) - (amount - cost_amount)
        if chain[0] <= 0 or chain[3] <= 0:
            expected[store][3 if chain[0] <= 0 else 4] += difference
            continue
        base = (qty, amount, cost_amount) if qty > 0 else (chain[0], chain[1], chain[2])
        by_price = amount_now - qty_now * base[1] / base[0]
        by_cost = qty_now * base[2] / base[0] - cost_now
        for position, effect in enumerate((by_price, by_cost, difference - by_price - by_cost)):
            expected[store][position] += effect
    report = change(db, by="store")
    assert report.keys() == {store for store, _ in sold}
    for store, row in report.items():
        assert [float(effect) for effect in effects(row)] == pytest.approx(
            [float(e) for e in expected[store]], abs=0.02
        )
