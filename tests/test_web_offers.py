"""What the web shop shows on its pages, and how it hears of every change."""

from __future__ import annotations

import datetime as dt
import threading
import time
from typing import Any

import pytest
from conftest import AS_OF, Company, Database

SOME_DAY = dt.date(2026, 6, 1)


class Pages:
    """The shop's own copy of prices and stock. It asks for what is newer than the last version it has got."""

    def __init__(self, db: Database) -> None:
        self.db = db
        self.versions = {"Prices": 0, "Stock": 0}

    def news(self, listed: str) -> list[dict[str, Any]]:
        rows = self.db.rows(f"EXEC web.List{listed} %d", self.versions[listed])
        assert [row["Version"] for row in rows] == sorted({row["Version"] for row in rows})
        if rows:
            self.versions[listed] = rows[-1]["Version"]
        return rows

    def prices(self) -> dict[str, tuple[Any, ...]]:
        return {row["ItemNo"]: (row["Price"], row["IsForSale"]) for row in self.news("Prices")}

    def stock(self) -> dict[tuple[str, str], int]:
        return {(row["LocationCode"], row["ItemNo"]): row["AvailableQty"] for row in self.news("Stock")}


def refresh(db: Database) -> None:
    db.run("EXEC web.RefreshOffers")


@pytest.fixture
def pages(company: Company, db: Database) -> Pages:
    """Item 1001 costs 100 and 1002 costs 50. S001 has ten of the first, and the warehouse five of the second."""
    db.run("UPDATE nav.[Item] SET [Unit Price] = 100")
    company.item("1002", price=50)
    company.location("S001")
    company.customer("WEB", price_group="WEB")
    db.run("INSERT INTO web.ServingLocation VALUES (N'S001', 1, 1, 3), (N'CENTRAL', 1, 0, 7)")
    company.post("S001", 10, AS_OF)
    company.post("CENTRAL", 5, AS_OF, item="1002")
    refresh(db)
    return Pages(db)


def test_a_new_shop_gets_everything_that_is_for_sale(pages: Pages, company: Company, db: Database) -> None:
    company.item("1003", price=10, blocked=True)
    company.item("1004")  # without a price
    company.insert("Item", {"No_": "DELIVERY", "Type": 1, "Unit Price": 60})
    refresh(db)
    assert pages.prices() == {"1001": (100, True), "1002": (50, True)}
    # One piece of everything is kept back in the store.
    assert pages.stock() == {("S001", "1001"): 9, ("CENTRAL", "1002"): 5}


def test_nothing_new_is_nothing_new(pages: Pages, db: Database) -> None:
    pages.prices(), pages.stock()
    refresh(db)
    assert (pages.prices(), pages.stock()) == ({}, {})


def test_only_what_has_changed_is_news(pages: Pages, company: Company, db: Database) -> None:
    pages.prices(), pages.stock()
    company.discount(10)
    company.post("CENTRAL", 3, AS_OF, item="1002")
    refresh(db)
    assert pages.prices() == {"1001": (90, True)}
    assert pages.stock() == {("CENTRAL", "1002"): 8}


def test_the_prices_are_those_of_the_web_shop(pages: Pages, company: Company, db: Database) -> None:
    pages.prices()
    company.price(80, sales_type=1, sales_code="WEB")
    company.price(70, sales_type=1, sales_code="KYIV")
    refresh(db)
    [row] = pages.news("Prices")
    assert (row["UnitPrice"], row["LineDiscountPercent"], row["Price"]) == (80, 0, 80)


def test_goods_that_are_sold_out_are_news_with_a_zero(pages: Pages, company: Company, db: Database) -> None:
    pages.stock()
    company.post("S001", -9, AS_OF)
    refresh(db)
    assert pages.stock() == {("S001", "1001"): 0}
    refresh(db)
    assert pages.stock() == {}
    company.post("S001", 1, AS_OF)
    refresh(db)
    assert pages.stock() == {("S001", "1001"): 1}


def test_promised_goods_are_not_offered(pages: Pages, company: Company, db: Database) -> None:
    pages.stock()
    company.transfer_line("S001", outstanding=2, item="1002")
    refresh(db)
    assert pages.stock() == {("CENTRAL", "1002"): 3}


def test_a_blocked_item_is_not_for_sale_until_it_is_free_again(pages: Pages, db: Database) -> None:
    pages.prices(), pages.stock()
    for blocked, stock in ((1, 0), (0, 9)):
        db.run("UPDATE nav.[Item] SET [Blocked] = %d WHERE [No_] = N'1001'", blocked)
        refresh(db)
        assert pages.prices() == {"1001": (100, not blocked)}
        assert pages.stock() == {("S001", "1001"): stock}


def test_a_place_that_takes_no_orders_offers_nothing(pages: Pages, db: Database) -> None:
    pages.stock()
    db.run("UPDATE web.ServingLocation SET TakesOrders = 0 WHERE LocationCode = N'S001'")
    refresh(db)
    assert pages.stock() == {("S001", "1001"): 0}


def test_a_change_that_is_still_on_its_way_is_not_passed_over(
    pages: Pages, db: Database, second_connection: Database
) -> None:
    """The first change has the lower version, and the second one ends first."""
    change = (
        "UPDATE web.OfferedStock SET AvailableQty = %d WHERE LocationCode = %s AND ItemNo = %s AND VariantCode = ''"
    )
    pages.stock()
    second_connection.run("BEGIN TRANSACTION")
    second_connection.run(change, 1, "S001", "1001")
    db.run(change, 2, "CENTRAL", "1002")
    assert pages.stock() == {}
    second_connection.run("COMMIT TRANSACTION")
    assert pages.stock() == {("S001", "1001"): 1, ("CENTRAL", "1002"): 2}


def test_two_refreshes_go_one_after_the_other(pages: Pages, db: Database, second_connection: Database) -> None:
    second_connection.run("BEGIN TRANSACTION")
    refresh(second_connection)
    thread = threading.Thread(target=refresh, args=(db,))
    thread.start()
    time.sleep(0.5)
    assert thread.is_alive()
    second_connection.run("COMMIT TRANSACTION")
    thread.join()
