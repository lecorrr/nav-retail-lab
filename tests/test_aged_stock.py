"""How old the goods in stock are, wherever they were before."""

from __future__ import annotations

import datetime as dt
from collections import Counter, defaultdict, deque
from decimal import Decimal
from typing import Any

import pytest
from conftest import SALE, TRANSFER, Company, Database, Row
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st

DAY = dt.timedelta(days=1)
JUNE_30 = dt.date(2026, 6, 30)


def june(day: int) -> dt.date:
    return dt.date(2026, 6, day)


@pytest.fixture
def places(company: Company) -> Company:
    company.location("S001")
    company.location("S002")
    company.insert("Location", {"Code": "TRANSIT", "Use As In-Transit": 1})
    return company


def ship(company: Company, order: str, pieces: int, on: dt.date, *, source: str = "CENTRAL") -> None:
    move(company, order, pieces, on, source, "TRANSIT")


def receive(company: Company, order: str, pieces: int, on: dt.date, *, store: str = "S001") -> None:
    move(company, order, pieces, on, "TRANSIT", store)


def move(company: Company, order: str, pieces: int, on: dt.date, *places: str) -> None:
    """Two entries of one document: out of the first place, into the second."""
    document = f"T{company.entry_no}"
    for place, quantity in zip(places, (-pieces, pieces), strict=True):
        company.post(place, quantity, on, entry_type=TRANSFER, document=document, transfer_order=order)


def arrivals(db: Database, place: str, on: dt.date = JUNE_30) -> list[tuple[Any, ...]]:
    """Pieces in a place by the day of June they came to the company, and the day they came to this place."""
    return [
        (int(row["Quantity"]), row["ArrivedOn"].day, row["HereSince"].day)
        for row in db.rows("EXEC rpt.StockByArrival %s", on)
        if row["LocationCode"] == place
    ]


def test_the_first_to_come_is_the_first_to_go(places: Company, db: Database) -> None:
    places.post("CENTRAL", 10, june(1))
    places.post("CENTRAL", 5, june(4))
    places.post("CENTRAL", -7, june(5))
    assert arrivals(db, "CENTRAL") == [(3, 1, 1), (5, 4, 4)]
    assert arrivals(db, "CENTRAL", june(4)) == [(10, 1, 1), (5, 4, 4)]
    places.post("CENTRAL", -4, june(6))
    assert arrivals(db, "CENTRAL") == [(4, 4, 4)]


def test_goods_keep_their_age_when_they_move(places: Company, db: Database) -> None:
    places.post("CENTRAL", 4, june(1))
    places.post("CENTRAL", 8, june(3))
    ship(places, "TO1", 6, june(5))
    assert arrivals(db, "TRANSIT") == [(4, 1, 5), (2, 3, 5)]
    receive(places, "TO1", 6, june(8))
    assert arrivals(db, "TRANSIT") == []
    assert arrivals(db, "S001") == [(4, 1, 8), (2, 3, 8)]
    places.post("S001", -3, june(9))
    assert arrivals(db, "S001") == [(1, 1, 8), (2, 3, 8)]
    # And on to the next store.
    ship(places, "TO2", 2, june(10), source="S001")
    receive(places, "TO2", 2, june(12), store="S002")
    assert arrivals(db, "S001") == [(1, 3, 8)]
    assert arrivals(db, "S002") == [(1, 1, 12), (1, 3, 12)]


def test_goods_on_the_road_stay_with_their_order(places: Company, db: Database) -> None:
    places.post("CENTRAL", 5, june(1))
    places.post("CENTRAL", 5, june(3))
    ship(places, "TO1", 5, june(5))
    ship(places, "TO2", 5, june(5))
    # The second van overtakes the first.
    receive(places, "TO2", 5, june(6), store="S002")
    assert arrivals(db, "S002") == [(5, 3, 6)]
    assert arrivals(db, "TRANSIT") == [(5, 1, 5)]


def test_an_order_that_comes_in_parts(places: Company, db: Database) -> None:
    places.post("CENTRAL", 3, june(1))
    places.post("CENTRAL", 7, june(3))
    ship(places, "TO1", 10, june(5))
    receive(places, "TO1", 4, june(6))
    receive(places, "TO1", 5, june(7))
    assert arrivals(db, "S001") == [(3, 1, 6), (1, 3, 6), (5, 3, 7)]
    assert arrivals(db, "TRANSIT") == [(1, 3, 5)]


def test_goods_that_a_customer_brings_back_are_new(places: Company, db: Database) -> None:
    places.post("CENTRAL", 2, june(1))
    places.post("CENTRAL", -2, june(2))
    places.post("CENTRAL", 1, june(9), entry_type=SALE)
    assert arrivals(db, "CENTRAL") == [(1, 9, 9)]


def test_costs_add_up_to_the_value_of_the_stock(places: Company, db: Database) -> None:
    for day in (1, 2, 3):
        places.post("CENTRAL", 1, june(day), cost=0)
    places.post("CENTRAL", 1, june(4), entry_type=2, cost=10)
    costs = [row["CostAmount"] for row in db.rows("EXEC rpt.StockByArrival %s", JUNE_30)]
    assert costs == [Decimal("2.5")] * 4
    places.post("CENTRAL", -1, june(5), cost=0)
    costs = [row["CostAmount"] for row in db.rows("EXEC rpt.StockByArrival %s", JUNE_30)]
    assert costs == [Decimal("3.33"), Decimal("3.34"), Decimal("3.33")]


def test_the_summary_by_age(places: Company, db: Database) -> None:
    places.insert("Item Category", {"Code": "TOYS", "Description": "Іграшки"})
    ages = {0: 1, 30: 2, 31: 4, 90: 8, 91: 16, 180: 32, 181: 64, 365: 128, 366: 256}
    for days, pieces in ages.items():
        places.post("CENTRAL", pieces, JUNE_30 - days * DAY, cost=pieces)
    rows = db.rows("EXEC rpt.AgedStock %s", JUNE_30)
    assert [(row["GroupedBy"], row["Code"], row["Name"]) for row in rows] == [
        ("category", "TOYS", "Іграшки"),
        ("store", "CENTRAL", "Location CENTRAL"),
    ]
    parts = ("UpTo30Days", "UpTo90Days", "UpTo180Days", "UpTo365Days", "Older")
    for row in rows:
        assert (row["Quantity"], row["CostAmount"]) == (511, 511)
        assert [row[part] for part in parts] == [3, 12, 48, 192, 256]
        assert float(row["AverageDays"]) == pytest.approx(sum(d * n for d, n in ages.items()) / 511, abs=0.05)
    # The list of the oldest goods begins where the summary does.
    [old] = db.rows("EXEC rpt.OldestStock %s", JUNE_30)
    assert old["CostAmount"] == rows[0]["UpTo365Days"] + rows[0]["Older"]


def test_the_oldest_goods_and_who_sells_them(places: Company, db: Database) -> None:
    places.item("1002")
    places.post("CENTRAL", 30, dt.date(2025, 12, 1))
    places.post("CENTRAL", 50, dt.date(2025, 12, 1), item="1002")
    for order, store in (("TO1", "S001"), ("TO2", "S002")):
        ship(places, order, 10, dt.date(2025, 12, 5))
        receive(places, order, 10, dt.date(2025, 12, 8), store=store)
    places.post("S001", -1, dt.date(2026, 2, 3))
    places.post("S002", -7, june(20))
    places.post("S001", 5, june(1))  # as many days old as is just not too old
    rows = db.rows("EXEC rpt.OldestStock %s, @OlderThan = 200", JUNE_30)
    assert [(row["LocationCode"], row["ItemNo"], row["Quantity"]) for row in rows] == [
        ("CENTRAL", "1002", 50),
        ("CENTRAL", "1001", 10),
        ("S001", "1001", 9),
        ("S002", "1001", 3),
    ]
    in_s001 = rows[2]
    assert (in_s001["Days"], in_s001["ArrivedOn"], in_s001["HereSince"]) == (
        211,
        dt.date(2025, 12, 1),
        dt.date(2025, 12, 8),
    )
    assert (in_s001["LastSold"], in_s001["SoldIn90Days"]) == (dt.date(2026, 2, 3), 0)
    assert (in_s001["BestStore"], in_s001["SoldThere"]) == ("S002", 7)
    assert (rows[3]["LastSold"], rows[3]["SoldIn90Days"], rows[3]["BestStore"]) == (june(20), 7, "")
    assert (rows[0]["LastSold"], rows[0]["BestStore"]) == (None, "")
    [only] = db.rows("EXEC rpt.OldestStock %s, @OlderThan = 210, @LocationCode = 'S001'", JUNE_30)
    assert only == in_s001
    assert db.rows("EXEC rpt.OldestStock %s, @OlderThan = 211", JUNE_30) == []


# A few days of trade in one item: what is bought, shipped, received, sold and brought back, day after day.
STEPS = st.lists(
    st.tuples(
        st.sampled_from(["buy", "ship", "ship", "receive", "receive", "sell", "bring back"]),
        st.integers(0, 2),  # which place, or which of the orders on the road
        st.integers(0, 1),  # where to
        st.integers(1, 9),  # how many
        st.integers(0, 2),  # days until it happens
    ),
    max_size=18,
)


@settings(max_examples=40, deadline=None, suppress_health_check=[HealthCheck.function_scoped_fixture])
@given(steps=STEPS)
def test_every_piece_has_the_age_that_it_would_have_with_a_label_on_it(
    places: Company, db: Database, steps: list[tuple[str, int, int, int, int]]
) -> None:
    """The same trade with every piece in a queue. A piece knows when it came, and nothing else is worked out."""
    places.forget_movements()
    queues: dict[str, deque[tuple[dt.date, dt.date]]] = defaultdict(deque)
    on_the_road: list[str] = []
    today = june(1)
    for number, (step, which, where_to, wanted, days) in enumerate(steps):
        today += days * DAY
        place = ("CENTRAL", "S001", "S002")[which]
        if step in ("buy", "bring back"):
            places.post(place, wanted, today, entry_type=0 if step == "buy" else SALE)
            queues[place].extend([(today, today)] * wanted)
        elif step == "receive" and on_the_road:
            order = on_the_road[which % len(on_the_road)]
            pieces = min(wanted, len(queues[order]))
            store = ("S001", "S002")[where_to]
            if pieces:
                receive(places, order, pieces, today, store=store)
            queues[store].extend((queues[order].popleft()[0], today) for _ in range(pieces))
        elif step in ("sell", "ship") and queues[place]:
            pieces = min(wanted, len(queues[place]))
            gone = [queues[place].popleft()[0] for _ in range(pieces)]
            if step == "sell":
                places.post(place, -pieces, today)
            else:
                order = f"TO{number}"
                ship(places, order, pieces, today, source=place)
                queues[order].extend((arrived, today) for arrived in gone)
                on_the_road.append(order)
    expected: Counter[tuple[str, dt.date, dt.date]] = Counter()
    for name, queue in queues.items():
        for arrived, here_since in queue:
            expected["TRANSIT" if name.startswith("TO") else name, arrived, here_since] += 1
    rows: list[Row] = db.rows("EXEC rpt.StockByArrival %s", today)
    assert {(row["LocationCode"], row["ArrivedOn"], row["HereSince"]): row["Quantity"] for row in rows} == expected
    value = db.value("SELECT COALESCE(SUM([Cost Amount]), 0) FROM nav.[Value Entry Totals]")
    assert sum(row["CostAmount"] for row in rows) == value
