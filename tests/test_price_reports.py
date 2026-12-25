"""The reports on prices: the list, the tags, why something costs what it costs, and what is wrong with the lines."""

from __future__ import annotations

import datetime as dt
from decimal import Decimal
from typing import Any

import pymssql
import pytest
from conftest import Company, Database, Row, Value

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


def test_lines_in_order_have_no_problems(store: Company, db: Database) -> None:
    store.price(90)
    store.price(85, sales_type=GROUP, sales_code="KYIV")
    store.price(80, sales_type=CUSTOMER, sales_code="WEB", first_day=MONDAY, last_day=MONDAY)
    store.price(70, minimum=3, unit="PCS")
    store.discount(10, sales_type=GROUP, sales_code="CLUB")
    store.discount(10, item="CLUB", type=1)
    assert problems(db) == []


@pytest.mark.parametrize(
    ("line", "problem"),
    [
        ({"item": "9999"}, ("unknown goods", "9999", "everybody", 90)),
        ({"sales_type": GROUP, "sales_code": "LVIV"}, ("unknown customer", "1001", "group LVIV", 90)),
        ({"sales_type": CUSTOMER, "sales_code": "S009"}, ("unknown customer", "1001", "customer S009", 90)),
        ({"first_day": MONDAY + DAY, "last_day": MONDAY}, ("ends before it starts", "1001", "everybody", 90)),
        ({"amount": 0}, ("no price", "1001", "everybody", 0)),
        ({"currency": "EUR"}, ("left out", "1001", "everybody", 90)),
        ({"with_vat": 0}, ("left out", "1001", "everybody", 90)),
        ({"unit": "BOX"}, ("left out", "1001", "everybody", 90)),
        ({"sales_type": CAMPAIGN, "sales_code": "XMAS"}, ("left out", "1001", "campaign XMAS", 90)),
    ],
)
def test_a_price_line_that_makes_no_sense_is_listed(
    store: Company, db: Database, line: dict[str, Any], problem: tuple[Any, ...]
) -> None:
    store.price(line.pop("amount", 90), **line)
    assert problems(db) == [problem]


@pytest.mark.parametrize(
    ("line", "problem"),
    [
        ({"item": "9999"}, ("unknown goods", "9999", "everybody", 10)),
        ({"item": "TOYS", "type": 1}, ("unknown goods", "items in TOYS", "everybody", 10)),
        # A group for prices is none for discounts.
        ({"sales_type": GROUP, "sales_code": "KYIV"}, ("unknown customer", "1001", "group KYIV", 10)),
        ({"percent": 101}, ("no discount", "1001", "everybody", 101)),
    ],
)
def test_a_discount_line_that_makes_no_sense_is_listed(
    store: Company, db: Database, line: dict[str, Any], problem: tuple[Any, ...]
) -> None:
    store.discount(line.pop("percent", 10), **line)
    assert problems(db) == [problem]


def test_lines_that_are_over_are_nobodys_problem_any_more(store: Company, db: Database) -> None:
    store.price(90, item="9999", last_day=SUNDAY)
    store.discount(101, last_day=SUNDAY)
    assert problems(db) == []


def test_a_new_price_that_the_old_one_keeps_from_being_taken(store: Company, db: Database) -> None:
    store.price(100)
    store.price(110, first_day=MONDAY)
    assert explain(db)[0] == ("to pay", "", 100, "the whole line")
    [row] = db.rows("EXEC rpt.PriceProblems %s", MONDAY.isoformat())
    assert (row["Problem"], row["Value"], row["FirstDay"]) == ("never taken", 110, MONDAY)
    assert row["Detail"] == "100.00 for everybody is valid at the same time and has no end"
    db.run("UPDATE nav.[Sales Price] SET [Ending Date] = %s WHERE [Unit Price] = 100", SUNDAY)
    assert explain(db)[0] == ("to pay", "", 110, "the whole line")
    assert problems(db) == []


@pytest.mark.parametrize(
    ("lower", "hides"),
    [
        ({}, True),
        ({"sales_type": GROUP, "sales_code": "KYIV"}, False),  # only from the customers of that group
        ({"first_day": MONDAY + DAY}, False),
        ({"last_day": MONDAY + 7 * DAY}, True),
        ({"last_day": MONDAY + 6 * DAY}, False),
        ({"minimum": 2}, False),
        ({"variant": "RED"}, False),
        ({"takes_discount": 0}, False),  # with a discount the higher one can be the better one
    ],
)
def test_a_price_is_hidden_only_while_another_is_always_better(
    store: Company, db: Database, lower: dict[str, Value], hides: bool
) -> None:
    store.price(110, first_day=MONDAY, last_day=MONDAY + 7 * DAY)
    store.price(90, **lower)
    assert [problem for problem, *_ in problems(db)] == (["never taken"] if hides else [])


def test_a_price_for_a_group_is_hidden_by_a_lower_one_for_everybody(store: Company, db: Database) -> None:
    store.price(90)
    store.price(95, sales_type=GROUP, sales_code="KYIV")
    store.price(95, sales_type=CUSTOMER, sales_code="WEB")
    assert problems(db) == [("never taken", "1001", "customer WEB", 95), ("never taken", "1001", "group KYIV", 95)]


def test_goods_that_somebody_gets_below_their_cost(store: Company, db: Database) -> None:
    # 40 without VAT is 48 with it. A card is needed to get below.
    store.price(50)
    assert problems(db) == []
    store.discount(5, sales_type=GROUP, sales_code="CLUB")
    [row] = db.rows("EXEC rpt.PriceProblems %s", MONDAY.isoformat())
    assert (row["Problem"], row["Goods"], row["ForWhom"], row["Value"]) == (
        "below cost", "1001", "group KYIV, card CLUB", Decimal("47.50"),
    )  # fmt: skip
    assert row["Detail"] == "39.58 without VAT, and the item costs 40.00"


# Sales off the list


def off_list(db: Database, **filters: Value) -> list[Row]:
    options = "".join(f", @{name} = %s" for name in filters)
    return db.rows(f"EXEC rpt.SalesOffPriceList '20260601', '20260630'{options}", *filters.values())


def test_sales_at_the_price_of_their_day_are_not_listed(store: Company, db: Database) -> None:
    store.discount(10, first_day=MONDAY, last_day=MONDAY)
    store.post("S001", -2, SUNDAY, sales=Decimal("166.67"))
    store.post("S001", -2, MONDAY, sales=150)
    store.post("S001", 1, MONDAY, entry_type=1, sales=-75)  # and one comes back
    assert off_list(db) == []


def test_a_sale_at_another_price_is_listed_with_the_difference(store: Company, db: Database) -> None:
    store.post("S001", -2, SUNDAY, sales=150)
    store.post("S001", -1, SUNDAY, item="1002", sales=Decimal("41.66"))  # a kopeck is rounding
    store.post("S001", 5, SUNDAY, cost=200)
    [row] = off_list(db)
    assert (row["PostingDate"], row["LocationCode"], row["ItemNo"], row["Quantity"]) == (SUNDAY, "S001", "1001", 2)
    assert (row["Amount"], row["ListAmount"], row["Difference"]) == (150, Decimal("166.67"), Decimal("-16.67"))
    assert off_list(db, LocationCode="S002") == []


# Questions that make no sense


@pytest.mark.parametrize(
    ("question", "answer"),
    [
        ("rpt.PriceList N'S009', '20260615'", "There is no such customer"),
        ("rpt.PriceList N'S001', NULL", "Give the day"),
        ("rpt.PriceTags N'S009', '20260615'", "There is no such customer"),
        ("rpt.PriceTags N'S001', NULL", "Give the day"),
        ("rpt.ExplainPrice N'9999', N'S001', '20260615'", "There is no such item"),
        ("rpt.ExplainPrice N'1001', N'S009', '20260615'", "There is no such customer"),
        ("rpt.ExplainPrice N'1001', N'S001', NULL", "Give the day"),
        ("rpt.PriceProblems NULL", "Give the day"),
        ("rpt.SalesOffPriceList '20260602', '20260601'", "whose first day is not after its last"),
    ],
)
def test_a_question_that_makes_no_sense_is_refused(store: Company, db: Database, question: str, answer: str) -> None:
    with pytest.raises(pymssql.Error, match=answer):
        db.run(f"EXEC {question}")
