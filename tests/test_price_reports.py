"""The reports on prices: the list, the tags, why something costs what it costs, and what is wrong with the lines."""

from __future__ import annotations

import datetime as dt
from decimal import Decimal
from typing import Any

import pytest
from conftest import Company, Database, Value

SUNDAY = dt.date(2026, 6, 14)
MONDAY = dt.date(2026, 6, 15)
DAY = dt.timedelta(days=1)
CUSTOMER, GROUP, CAMPAIGN = 0, 1, 3


@pytest.fixture
def store(company: Company, db: Database) -> Company:
    """S001 carries items 1001 and 1002, at 100 and 50. The web shop sells 1003 as well."""
    company.location("S001")
    company.item("1002", price=50, cost=20)
    company.item("1003", price=70, cost=20)
    db.run("UPDATE nav.[Item] SET [Unit Price] = 100, [Unit Cost] = 40 WHERE [No_] = N'1001'")
    for item in ("1001", "1002"):
        company.sku("S001", item=item)
    for table, code in (("Customer Price Group", "KYIV"), ("Customer Price Group", "WEB")):
        company.insert(table, {"Code": code})
    for table in ("Customer Discount Group", "Item Discount Group"):
        company.insert(table, {"Code": "CLUB"})
    company.customer("S001", price_group="KYIV")
    company.customer("WEB", price_group="WEB")
    company.insert(
        "VAT Posting Setup", {"VAT Bus_ Posting Group": "DOMESTIC", "VAT Prod_ Posting Group": "VAT20", "VAT _": 20}
    )
    return company


# The list


def price_list(db: Database, customer: str, card: str | None = None) -> dict[str, tuple[Any, ...]]:
    rows = db.rows("EXEC rpt.PriceList %s, %s, %s", customer, MONDAY.isoformat(), card)
    return {row["ItemNo"]: (row["UnitPrice"], row["DiscountPercent"], row["Price"]) for row in rows}


def test_a_store_has_its_own_items_and_the_web_shop_all_of_them(store: Company, db: Database) -> None:
    store.item("1004", price=10, blocked=True)
    store.insert("Item", {"No_": "DELIVERY", "Type": 1, "Unit Price": 60})
    assert price_list(db, "S001") == {"1001": (100, 0, 100), "1002": (50, 0, 50)}
    assert price_list(db, "WEB") == {"1001": (100, 0, 100), "1002": (50, 0, 50), "1003": (70, 0, 70)}


def test_the_list_says_whose_price_it_is(store: Company, db: Database) -> None:
    store.price(90, sales_type=GROUP, sales_code="KYIV")
    store.discount(10, sales_type=GROUP, sales_code="CLUB", last_day=SUNDAY + 7 * DAY)
    assert price_list(db, "S001", "CLUB")["1001"] == (90, 10, 81)
    [first, second] = db.rows("EXEC rpt.PriceList N'S001', %s, N'CLUB'", MONDAY.isoformat())
    assert (first["PriceFor"], first["DiscountFor"], first["LastDay"]) == ("group KYIV", "group CLUB", SUNDAY + 7 * DAY)
    assert (second["PriceFor"], second["DiscountFor"], second["LastDay"]) == ("item card", "", None)


# The tags


def tags(db: Database, on: dt.date = MONDAY) -> dict[str, tuple[Any, ...]]:
    rows = db.rows("EXEC rpt.PriceTags N'S001', %s", on.isoformat())
    return {row["ItemNo"]: (row["OldPrice"], row["Price"], row["LastDay"]) for row in rows}


def test_a_tag_is_changed_when_a_promotion_begins_and_when_it_is_over(store: Company, db: Database) -> None:
    store.discount(10, first_day=MONDAY, last_day=SUNDAY + 7 * DAY)
    assert tags(db, SUNDAY) == {}
    assert tags(db) == {"1001": (100, 90, SUNDAY + 7 * DAY)}
    assert tags(db, MONDAY + DAY) == {}
    assert tags(db, MONDAY + 7 * DAY) == {"1001": (90, 100, None)}


def test_a_promotion_that_goes_on_for_another_week_needs_a_tag_with_the_new_day(store: Company, db: Database) -> None:
    store.discount(10, first_day=MONDAY - 7 * DAY, last_day=SUNDAY)
    store.discount(10, first_day=MONDAY, last_day=SUNDAY + 7 * DAY)
    assert tags(db) == {"1001": (90, 90, SUNDAY + 7 * DAY)}


def test_the_same_price_to_pay_after_another_usual_price_is_a_new_tag(store: Company, db: Database) -> None:
    store.price(120, first_day=MONDAY)
    store.discount(25, first_day=MONDAY)
    store.price(90, item="1002", first_day=MONDAY, sales_type=GROUP, sales_code="WEB")
    [tag] = db.rows("EXEC rpt.PriceTags N'S001', %s", MONDAY.isoformat())
    assert (tag["ItemNo"], tag["OldPrice"], tag["UnitPrice"], tag["DiscountPercent"], tag["Price"]) == (
        "1001", 100, 120, 25, 90,
    )  # fmt: skip


def test_a_tag_has_the_bar_code_and_the_stock(store: Company, db: Database) -> None:
    store.discount(10, first_day=MONDAY)
    store.post("S001", 7, SUNDAY)
    store.post("S001", -2, SUNDAY)
    store.post("CENTRAL", 50, SUNDAY)
    for code, kind, discontinued in [("2000001000014", 3, 1), ("2000001000021", 3, 0), ("VENDOR-77", 2, 0)]:
        store.insert(
            "Item Cross Reference",
            {
                "Item No_": "1001",
                "Cross-Reference Type": kind,
                "Cross-Reference No_": code,
                "Discontinue Bar Code": discontinued,
            },
        )
    [tag] = db.rows("EXEC rpt.PriceTags N'S001', %s", MONDAY.isoformat())
    assert (tag["BarCode"], tag["OnHandQty"]) == ("2000001000021", 5)


# Why it costs that much


def explain(db: Database, **question: Value) -> list[tuple[Any, ...]]:
    options = "".join(f", @{name} = %s" for name in question)
    rows = db.rows(
        f"EXEC rpt.ExplainPrice @ItemNo = N'1001', @CustomerNo = N'S001', @OnDate = %s{options}",
        MONDAY.isoformat(),
        *question.values(),
    )
    return [(row["Kind"], row["ForWhom"], row["Value"], row["Verdict"]) for row in rows]


def test_every_line_says_what_became_of_it(store: Company, db: Database) -> None:
    db.run("UPDATE nav.[Item] SET [Item Disc_ Group] = N'CLUB'")
    store.price(110)
    store.price(105, sales_type=GROUP, sales_code="KYIV")
    store.price(80, sales_type=GROUP, sales_code="WEB")
    store.price(95, first_day=MONDAY + DAY)
    store.price(85, minimum=3)
    store.discount(10)
    store.discount(20, last_day=SUNDAY, first_day=SUNDAY)
    store.discount(5, item="CLUB", type=1, sales_type=GROUP, sales_code="CLUB")
    assert explain(db) == [
        ("to pay", "", Decimal("94.50"), "the whole line"),
        ("price", "group KYIV", 105, "taken"),
        ("price", "everybody", 95, "not yet"),
        ("price", "everybody", 85, "too few"),
        ("price", "everybody", 110, "not the lowest"),
        ("price", "group WEB", 80, "other customers"),
        ("price", "item card", 100, "there is a price line"),
        ("discount %", "everybody", 10, "taken"),
        ("discount %", "group CLUB, items in CLUB", 5, "other customers"),
        ("discount %", "everybody", 20, "over"),
    ]
    with_card = explain(db, DiscountGroupCode="CLUB", Quantity=3)
    assert with_card[0] == ("to pay", "", Decimal("229.50"), "the whole line")
    assert ("discount %", "group CLUB, items in CLUB", 5, "not the largest") in with_card


def test_it_says_when_the_price_takes_no_discount(store: Company, db: Database) -> None:
    store.price(80, takes_discount=0)
    store.discount(10)
    assert explain(db) == [
        ("to pay", "", 80, "the whole line"),
        ("price", "everybody", 80, "taken"),
        ("price", "item card", 100, "there is a price line"),
        ("discount %", "everybody", 10, "the price takes none"),
    ]


def test_without_lines_the_card_is_the_reason(store: Company, db: Database) -> None:
    assert explain(db) == [("to pay", "", 100, "the whole line"), ("price", "item card", 100, "taken")]


# What is wrong with the lines


def problems(db: Database) -> list[tuple[Any, ...]]:
    rows = db.rows("EXEC rpt.PriceProblems %s", MONDAY.isoformat())
    return [(row["Problem"], row["Goods"], row["ForWhom"], row["Value"]) for row in rows]


# Sales off the list


# Questions that make no sense
