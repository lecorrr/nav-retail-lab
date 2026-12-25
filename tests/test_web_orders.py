"""Orders from the web shop: what they cost, and what can be promised."""

from __future__ import annotations

import datetime as dt
import json

import pytest
from conftest import AS_OF, Company, Database, Row

DAY = dt.timedelta(days=1)


class Shop:
    """The web shop. It sells item 1001 for 100 and item 1002 for 50."""

    def __init__(self, db: Database, company: Company) -> None:
        self.db = db
        self.company = company

    def message(
        self, no: str, *, item: str = "1001", quantity: int = 1, place: str = "S001", **fields: object
    ) -> dict[str, object]:
        """An order for one item, as the shop sends it."""
        line = {"itemNo": item, "quantity": quantity, "amount": quantity * {"1001": 100, "1002": 50}[item]}
        return {"orderNo": no, "customerNo": "WEB", "locationCode": place, "lines": [line], **fields}

    def send(self, message: object, procedure: str = "QuoteOrder") -> list[Row]:
        return self.db.rows(f"EXEC web.{procedure} %s", json.dumps(message))

    def free(self, item: str = "1001", place: str = "S001") -> int:
        """How many pieces the next customer can have."""
        [row] = self.send(self.message("", item=item, place=place), "QuoteOrder")
        return int(row["AvailableQty"])


def today(db: Database) -> dt.date:
    day: dt.date = db.value("SELECT CAST(Moment AS date) FROM util.LocalTime(SYSUTCDATETIME())")
    return day


@pytest.fixture
def shop(company: Company, db: Database) -> Shop:
    """S001 has ten of the first item and three of the second, and the warehouse twenty of the first."""
    db.run("UPDATE nav.[Item] SET [Unit Price] = 100")
    company.location("S001")
    company.item("1002", price=50)
    company.customer("WEB", price_group="WEB")
    db.run(
        "INSERT INTO web.ServingLocation (LocationCode, TakesOrders, KeepBackQty, KeepDays)"
        " VALUES (N'S001', 1, 0, 3), (N'CENTRAL', 1, 0, 7)"
    )
    company.post("S001", 10, AS_OF)
    company.post("S001", 3, AS_OF, item="1002")
    company.post("CENTRAL", 20, AS_OF)
    return Shop(db, company)


def test_a_quote_reserves_nothing_and_needs_no_amounts(shop: Shop) -> None:
    lines = [{"itemNo": "1001", "quantity": 4}, {"itemNo": "1002", "quantity": 4, "amount": 200}]
    for _ in range(2):
        quoted = shop.send(shop.message("", lines=lines), "QuoteOrder")
        assert [(row["Status"], row["LineAmount"], row["AvailableQty"], row["Outcome"]) for row in quoted] == [
            ("Quote", 400, 10, "ok"),
            ("Quote", 200, 3, "not enough"),
        ]


def test_prices_are_those_of_the_day_in_kyiv(shop: Shop, db: Database) -> None:
    shop.company.discount(10, first_day=today(db), last_day=today(db))
    [row] = shop.send(shop.message(""), "QuoteOrder")
    assert row["LineAmount"] == 90


@pytest.mark.parametrize(
    ("utc", "kyiv"),
    [
        ("2026-12-20T21:59:59", "2026-12-20"),
        ("2026-12-20T22:00:00", "2026-12-21"),
        ("2026-06-14T20:59:59", "2026-06-14"),
        ("2026-06-14T21:00:00", "2026-06-15"),
    ],
)
def test_the_day_begins_at_midnight_in_kyiv(db: Database, utc: str, kyiv: str) -> None:
    assert str(db.value("SELECT CAST(Moment AS date) FROM util.LocalTime(%s)", utc)) == kyiv


# Goods that somebody else has


def test_a_store_keeps_some_pieces_back(shop: Shop, db: Database) -> None:
    db.run("UPDATE web.ServingLocation SET KeepBackQty = 2 WHERE LocationCode = N'S001'")
    assert (shop.free(), shop.free("1002")) == (8, 1)
    db.run("UPDATE web.ServingLocation SET KeepBackQty = 5 WHERE LocationCode = N'S001'")
    assert (shop.free(), shop.free("1002")) == (5, 0)


def test_goods_on_a_transfer_order_belong_to_the_store_that_gets_them(shop: Shop) -> None:
    shop.company.transfer_line("S002", outstanding=15, in_transit=3)
    assert shop.free(place="CENTRAL") == 5


def test_goods_on_the_road_are_not_promised_a_second_time(shop: Shop, db: Database) -> None:
    shop.company.transfer_line("S002", outstanding=6, in_transit=4)
    shop.company.transfer_line("S002", outstanding=4, derived_from=10000)
    assert db.rows("SELECT LocationCode, Quantity FROM stock.Promised") == [{"LocationCode": "CENTRAL", "Quantity": 6}]
