"""price.BestPrice, one test per rule, and against Navision's own way of looking for a price."""

from __future__ import annotations

import datetime as dt
import random
from decimal import ROUND_HALF_UP, Decimal
from typing import Any

import pytest
from conftest import EVERYBODY, Company, Database, Row, Value
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st

DAY = dt.date(2026, 6, 10)
CUSTOMER, GROUP, CAMPAIGN = 0, 1, 3


@pytest.fixture
def goods(company: Company, db: Database) -> Company:
    """Item 1001 costs 100 by its card. S001 has the prices of the group KYIV, and the web shop those of WEB."""
    db.run("UPDATE nav.[Item] SET [Unit Price] = 100, [Item Disc_ Group] = N'TOYS'")
    company.customer("S001", price_group="KYIV")
    company.customer("WEB", price_group="WEB", discount_group="REGULAR")
    return company


def ask(db: Database, **question: Value) -> list[Row]:
    usual: dict[str, Value] = {
        "item": "1001",
        "variant": "",
        "quantity": 1,
        "customer": "S001",
        "card": None,
        "on": DAY,
    }
    return db.rows("SELECT * FROM price.BestPrice(%s, %s, %s, %s, %s, %s)", *(usual | question).values())


def price(db: Database, **question: Value) -> tuple[Any, ...]:
    """The price of one piece, and how it comes about."""
    [row] = ask(db, **question)
    return row["UnitPrice"], row["LineDiscountPercent"], row["Price"]


def test_without_any_line_the_item_card_has_the_price(goods: Company, db: Database) -> None:
    assert price(db) == (100, 0, 100)


def test_a_price_line_goes_before_the_item_card_even_if_it_is_higher(goods: Company, db: Database) -> None:
    goods.price(120)
    assert price(db) == (120, 0, 120)


def test_the_lowest_price_wins_whoever_it_is_for(goods: Company, db: Database) -> None:
    goods.price(120)
    goods.price(110, sales_type=GROUP, sales_code="KYIV")
    goods.price(115, sales_type=CUSTOMER, sales_code="S001")
    assert price(db) == (110, 0, 110)
    assert price(db, customer="WEB") == (120, 0, 120)


@pytest.mark.parametrize(
    ("line", "counts"),
    [
        ({"sales_type": EVERYBODY}, True),
        ({"sales_type": GROUP, "sales_code": "KYIV"}, True),
        ({"sales_type": GROUP, "sales_code": "WEB"}, False),
        ({"sales_type": GROUP, "sales_code": ""}, False),
        ({"sales_type": CUSTOMER, "sales_code": "S001"}, True),
        ({"sales_type": CUSTOMER, "sales_code": "S002"}, False),
        # A customer's number in place of a group's code, and the other way round
        ({"sales_type": GROUP, "sales_code": "S001"}, False),
        ({"sales_type": CUSTOMER, "sales_code": "KYIV"}, False),
        ({"last_day": DAY}, True),
        ({"last_day": DAY - dt.timedelta(days=1)}, False),
        ({"first_day": DAY}, True),
        ({"first_day": DAY + dt.timedelta(days=1)}, False),
        ({"minimum": 1}, True),
        ({"minimum": 2}, False),
        ({"unit": "PCS"}, True),
        # What the chain has none of
        ({"unit": "BOX"}, False),
        ({"currency": "EUR"}, False),
        ({"variant": "RED"}, False),
        ({"sales_type": CAMPAIGN, "sales_code": "XMAS"}, False),
    ],
)
def test_a_line_counts_for_whom_and_when_it_says(
    goods: Company, db: Database, line: dict[str, Value], counts: bool
) -> None:
    goods.price(80, **line)
    assert price(db) == ((80, 0, 80) if counts else (100, 0, 100))
    db.run("DELETE FROM nav.[Sales Price]")
    if line.get("sales_type") == GROUP:
        # The groups for prices and for discounts are different ones.
        line = line | {
            "sales_code": {"KYIV": "REGULAR", "WEB": "CLUB"}.get(str(line["sales_code"]), line["sales_code"])
        }
    elif line.get("sales_type") == CUSTOMER:
        line = line | {"sales_code": {"S001": "WEB"}.get(str(line["sales_code"]), line["sales_code"])}
    goods.discount(20, **line)
    assert price(db, customer="WEB") == ((100, 20, 80) if counts else (100, 0, 100))


def test_a_customer_without_a_group_gets_no_price_of_a_group_without_a_code(goods: Company, db: Database) -> None:
    goods.customer("S002")
    goods.price(80, sales_type=GROUP, sales_code="")
    goods.discount(20, sales_type=GROUP, sales_code="")
    assert price(db, customer="S002") == (100, 0, 100)


@pytest.mark.parametrize("line", [{"with_vat": 0}, {"amount": 0}, {"amount": -5}])
def test_a_price_without_vat_and_one_of_zero_are_left_out(goods: Company, db: Database, line: dict[str, Any]) -> None:
    goods.price(line.pop("amount", 80), **line)
    assert price(db) == (100, 0, 100)


def test_the_largest_discount_wins(goods: Company, db: Database) -> None:
    goods.discount(10)
    goods.discount(15, sales_type=GROUP, sales_code="REGULAR")
    goods.discount(12, sales_type=CUSTOMER, sales_code="WEB")
    assert price(db) == (100, 10, 90)
    assert price(db, customer="WEB") == (100, 15, 85)


def test_a_discount_can_be_for_a_group_of_items(goods: Company, db: Database) -> None:
    goods.item("1002", price=50)
    goods.discount(20, item="TOYS", type=1)
    goods.discount(30, item="", type=1)  # an item without a group is not in the group without a code
    assert price(db) == (100, 20, 80)
    assert price(db, item="1002") == (50, 0, 50)


def test_a_card_stands_in_for_the_customers_own_group(goods: Company, db: Database) -> None:
    goods.discount(10, sales_type=GROUP, sales_code="REGULAR")
    goods.discount(5, sales_type=GROUP, sales_code="CLUB")
    assert price(db, customer="WEB") == (100, 10, 90)
    assert price(db, customer="WEB", card="CLUB") == (100, 5, 95)
    assert price(db, customer="S001", card="CLUB") == (100, 5, 95)


def test_the_price_that_wins_is_the_lowest_after_the_discount(goods: Company, db: Database) -> None:
    goods.price(100)
    goods.price(90, sales_type=GROUP, sales_code="KYIV", takes_discount=0)
    assert price(db) == (90, 0, 90)
    goods.discount(5)
    assert price(db) == (90, 0, 90)
    goods.discount(15, sales_type=GROUP, sales_code="CLUB")
    assert price(db, card="CLUB") == (100, 15, 85)


def test_the_customers_own_switch_is_for_the_item_card_only(goods: Company, db: Database) -> None:
    goods.customer("S002", takes_discount=False)
    goods.discount(10)
    assert price(db, customer="S002") == (100, 0, 100)
    goods.price(100)
    assert price(db, customer="S002") == (100, 10, 90)


def test_a_line_for_the_variant_goes_first_whatever_it_says(goods: Company, db: Database) -> None:
    goods.price(80)
    goods.price(110, variant="RED")
    goods.discount(20)
    goods.discount(5, variant="RED")
    assert price(db) == (80, 20, 64)
    assert price(db, variant="RED") == (110, 5, Decimal("104.50"))


def test_more_pieces_can_cost_less(goods: Company, db: Database) -> None:
    goods.price(100)
    goods.price(90, minimum=3)
    goods.discount(10, minimum=5)
    assert [ask(db, quantity=quantity)[0]["LineAmount"] for quantity in (2, 3, 5)] == [200, 270, 405]


@pytest.mark.parametrize(
    ("asked", "amounts"),
    [
        # Price, discount and quantity, and then what one piece costs and what the line comes to. The discount is taken
        # from the whole line and rounded once, so three pieces are not three times one.
        (("35.50", "15", 3), ("30.17", "90.52")),
        (("0.05", "50", 3), ("0.02", "0.07")),
        (("1209.00", "15", 1), ("1027.65", "1027.65")),
        (("99.99", "33.333", 7), ("66.66", "466.62")),
        (("0.333", "0", 3), ("0.33", "1.00")),
        (("10.00", "100", 2), ("0.00", "0.00")),
    ],
)
def test_amounts_are_rounded_as_navision_rounds_them(
    goods: Company, db: Database, asked: tuple[str, str, int], amounts: tuple[str, str]
) -> None:
    unit_price, percent, quantity = asked
    goods.price(Decimal(unit_price))
    goods.discount(Decimal(percent))
    [row] = ask(db, quantity=quantity)
    assert (row["Price"], row["LineAmount"]) == tuple(map(Decimal, amounts))


def test_it_says_which_lines_it_took_and_until_when(goods: Company, db: Database) -> None:
    sunday = dt.date(2026, 6, 14)
    goods.price(90, sales_type=GROUP, sales_code="KYIV", first_day=dt.date(2026, 6, 1))
    [row] = ask(db)
    assert (row["PriceSalesType"], row["PriceSalesCode"], row["PriceStartingDate"], row["LastDay"]) == (
        GROUP, "KYIV", dt.date(2026, 6, 1), None,
    )  # fmt: skip
    assert row["DiscountSalesType"] is None
    goods.discount(10, last_day=sunday)
    [row] = ask(db)
    assert (row["DiscountSalesType"], row["LastDay"]) == (EVERYBODY, sunday)
    db.run("UPDATE nav.[Sales Price] SET [Ending Date] = '20260612'")
    assert ask(db)[0]["LastDay"] == dt.date(2026, 6, 12)


def test_nobody_and_nothing_have_no_price(goods: Company, db: Database) -> None:
    assert ask(db, item="9999") == []
    assert ask(db, customer="S009") == []


# Navision's own way. Codeunit 7000 goes through the lines one by one and keeps the best so far.


def to_kopecks(amount: Decimal) -> Decimal:
    return amount.quantize(Decimal("0.01"), ROUND_HALF_UP)


def goes_first(line: Row, best: Row, *, is_better: bool) -> bool:
    """A line for the variant beats every line for all of them, and never loses to one."""
    if bool(line["variant"]) != bool(best["variant"]):
        return bool(line["variant"])
    return is_better


def like_navision(card_price: int, prices: list[Row], discounts: list[Row], quantity: int) -> tuple[Decimal, Decimal]:
    """CalcBestLineDisc and then CalcBestUnitPrice, line by line. Returns the unit price and the discount."""

    def is_valid(line: Row) -> bool:
        ends_early = line["last_day"] is not None and line["last_day"] < DAY
        return bool(line["counts"] and line["first_day"] <= DAY and not ends_early and line["minimum"] <= quantity)

    best_discount: Row = {"value": Decimal(0), "variant": ""}
    for line in filter(is_valid, discounts):
        if goes_first(line, best_discount, is_better=line["value"] > best_discount["value"]):
            best_discount = line

    def amount(line: Row) -> Decimal:
        percent = best_discount["value"] if line["takes_discount"] else 0
        return Decimal(line["value"] * (100 - percent))

    best_price: Row | None = None
    for line in filter(is_valid, prices):
        if best_price is None or goes_first(line, best_price, is_better=amount(line) < amount(best_price)):
            best_price = line
    if best_price is None:
        return Decimal(card_price), best_discount["value"]
    return best_price["value"], best_discount["value"] if best_price["takes_discount"] else Decimal(0)


def random_lines(source: random.Random, count: int, codes: dict[int, tuple[list[str], str]]) -> list[Row]:
    """Lines around the day that is asked for. `codes` has the codes of each sales type, and the one that counts."""
    lines: dict[tuple[Any, ...], Row] = {}
    for _ in range(count):
        sales_type = source.choice([CUSTOMER, GROUP, EVERYBODY, EVERYBODY])
        among, own = codes[sales_type]
        code = source.choice(among)
        first = source.choice(
            [dt.date(1753, 1, 1), DAY - dt.timedelta(days=source.randint(0, 3)), DAY + dt.timedelta(1)]
        )
        line = {
            "sales_type": sales_type,
            "sales_code": code,
            "first_day": first,
            "last_day": source.choice([None, None, DAY - dt.timedelta(days=1), DAY, DAY + dt.timedelta(days=5)]),
            "minimum": source.choice([0, 0, 1, 2, 5]),
            "variant": source.choice(["", "", "", "RED"]),
            "value": Decimal(source.randint(60, 140)),
            "takes_discount": source.random() < 0.7,
            "counts": code == own,
        }
        # The primary key of both tables
        lines[sales_type, code, first, line["variant"], line["minimum"]] = line
    return list(lines.values())


@settings(max_examples=60, deadline=None, suppress_health_check=[HealthCheck.function_scoped_fixture])
@given(seed=st.integers(0, 2**32), quantity=st.integers(1, 6), variant=st.sampled_from(["", "RED"]))
def test_the_answer_is_that_of_navisions_loop(db: Database, seed: int, quantity: int, variant: str) -> None:
    db.clear()
    company = Company(db)
    company.item("1001", price=100)
    company.customer("S001", price_group="KYIV", discount_group="CLUB")
    source = random.Random(seed)  # noqa: S311 - a test, not a secret
    prices = random_lines(source, 6, {0: (["S001", "S002"], "S001"), 1: (["KYIV", "WEB"], "KYIV"), 2: ([""], "")})
    discounts = random_lines(source, 6, {0: (["S001", "S002"], "S001"), 1: (["CLUB", "WEB"], "CLUB"), 2: ([""], "")})
    for line in discounts:
        line["value"] = Decimal(source.randint(0, 40))
    for lines, add in ((prices, company.price), (discounts, company.discount)):
        for line in lines:
            fields = {name: line[name] for name in ("sales_type", "sales_code", "first_day", "minimum", "variant")}
            if line["last_day"]:
                fields["last_day"] = line["last_day"]
            if lines is prices:
                fields["takes_discount"] = int(line["takes_discount"])
            add(line["value"], **fields)
            line["counts"] = line["counts"] and line["variant"] in ("", variant)
    unit_price, percent = like_navision(100, prices, discounts, quantity)
    [row] = ask(db, quantity=quantity, variant=variant)
    whole = to_kopecks(unit_price * quantity)
    # What a customer pays has to agree. Two lines can be equally good, 90 without a discount and 100 less 10%.
    assert row["LineAmount"] == whole - to_kopecks(whole * percent / 100)
