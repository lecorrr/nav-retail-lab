"""The same price lists in SQL Server and in a running Business Central, and the same questions to both.

SQL Server answers with price.BestPrice. Business Central answers with codeunit 7000 and its sales line: the code that
Navision's prices come from. `make bc-test` runs this."""

from __future__ import annotations

import datetime as dt
import json
import random
from decimal import Decimal

import pytest
from business_central import BusinessCentral
from conftest import Company, Database, Row, Value
from lab_transfer import call_lab

DAY = dt.date(2026, 12, 21)
NO_DATE = dt.date(1753, 1, 1)
ITEMS = [f"LAB{number:02}" for number in range(30)]
CUSTOMERS = ["LAB-A", "LAB-B", "LAB-C"]
# The codes that a line can have, by its sales type: a customer, a group of customers, everybody or a campaign.
PRICES_FOR = (CUSTOMERS, ["KYIV", "WEB"], [""], ["SUMMER"])
DISCOUNTS_FOR = (CUSTOMERS, ["CLUB", "STAFF"], [""], ["SUMMER"])

ASK_SQL_SERVER = """
SELECT p.UnitPrice AS unitPrice, p.LineDiscountPercent AS [percent], p.LineAmount AS lineAmount
FROM OPENJSON(%s) AS q
CROSS APPLY OPENJSON(q.[value]) WITH
    (itemNo nvarchar(20), variantCode nvarchar(10), quantity decimal(15, 5), customerNo nvarchar(20), [date] date) AS a
OUTER APPLY price.BestPrice(a.itemNo, a.variantCode, a.quantity, a.customerNo, NULL, a.[date]) AS p
ORDER BY CAST(q.[key] AS int)
"""


@pytest.fixture
def bc() -> BusinessCentral:
    return BusinessCentral.from_environment()


def random_line(luck: random.Random, codes: tuple[list[str], ...]) -> dict[str, Value]:
    """For whom, when and for how many. Now and then for something that nobody here buys: a box, or in euros."""
    sales_type = luck.choice((0, 1, 2, 2, 2, 3))
    return {
        "sales_type": sales_type,
        "sales_code": luck.choice(codes[sales_type]),
        "minimum": luck.choice((0, 0, 1, 2, 3, 5)),
        "variant": luck.choice(("", "", "", "RED")),
        "unit": luck.choice(("", "", "PCS", "BOX")),
        "currency": luck.choice(("", "", "", "", "EUR")),
        "first_day": NO_DATE if luck.random() < 0.3 else DAY + dt.timedelta(days=luck.randint(-4, 2)),
        "last_day": NO_DATE if luck.random() < 0.5 else DAY + dt.timedelta(days=luck.randint(-2, 4)),
    }


def fill(company: Company, luck: random.Random) -> None:
    """Up to eight price lines and eight discount lines for each item, and discounts for groups of items."""
    company.customer("LAB-A", price_group="KYIV", discount_group="CLUB")
    company.customer("LAB-B", price_group="WEB", discount_group="STAFF", takes_discount=False)
    company.customer("LAB-C")
    prices, discounts = {}, {}
    for number, item in enumerate(ITEMS):
        company.item(
            item, price=Decimal(luck.randint(100, 9999)) / 100, discount_group=("TOYS", "FOOD", "")[number % 3]
        )
        for _ in range(luck.randint(0, 8)):
            line = random_line(luck, PRICES_FOR) | {"item": item}
            prices[key_of(line)] = line
        for _ in range(luck.randint(0, 8)):
            line = random_line(luck, DISCOUNTS_FOR) | {"item": item, "type": 0}
            discounts[key_of(line)] = line
    for _ in range(10):
        line = random_line(luck, DISCOUNTS_FOR) | {"group": luck.choice(("TOYS", "FOOD")), "type": 1}
        discounts[key_of(line)] = line
    for line in prices.values():
        company.price(Decimal(luck.randint(50, 9999)) / 100, takes_discount=int(luck.random() < 0.7), **line)
    for line in discounts.values():
        company.discount(Decimal(luck.randint(0, 200)) / 4, **line)


def key_of(line: dict[str, Value]) -> tuple[Value, ...]:
    """The primary key of both tables has everything but the last day."""
    return tuple(value for name, value in line.items() if name != "last_day")


def random_questions(db: Database, luck: random.Random) -> list[Row]:
    customers = db.rows(
        "SELECT [No_] AS customerNo, [Customer Price Group] AS priceGroup, [Customer Disc_ Group] AS discountGroup,"
        " CAST([Allow Line Disc_] AS bit) AS takesDiscount FROM nav.[Customer]"
    )
    return [
        luck.choice(customers)
        | {
            "itemNo": item,
            "variantCode": luck.choice(("", "", "RED")),
            "unitCode": "PCS",
            "quantity": luck.randint(1, 6),
            "date": DAY + dt.timedelta(days=luck.randint(-3, 3)),
        }
        for item in ITEMS
        for _ in range(15)
    ]


def price_lists(db: Database) -> dict[str, list[Row]]:
    """The tables of SQL Server in the form that the lab's extension takes. A blank date is left out."""
    shared = """
        [Sales Type] AS salesType, [Sales Code] AS salesCode, [Variant Code] AS variantCode,
        [Unit of Measure Code] AS unitCode, [Currency Code] AS currencyCode, [Minimum Quantity] AS minimumQuantity,
        CAST(NULLIF([Starting Date], '17530101') AS date) AS startingDate,
        CAST(NULLIF([Ending Date], '17530101') AS date) AS endingDate"""
    tables = {
        "items": "SELECT [No_] AS no, [Unit Price] AS unitPrice, [Item Disc_ Group] AS discountGroup"
        " FROM nav.[Item] WHERE [No_] LIKE N'LAB%'",
        "prices": f"SELECT [Item No_] AS itemNo, [Unit Price] AS unitPrice, {shared},"
        " CAST([Allow Line Disc_] AS bit) AS takesDiscount FROM nav.[Sales Price]",
        "discounts": f"SELECT [Type] AS type, [Code] AS code, [Line Discount _] AS [percent], {shared}"
        " FROM nav.[Sales Line Discount]",
    }
    return {
        name: [{key: value for key, value in row.items() if value is not None} for row in db.rows(query)]
        for name, query in tables.items()
    }


def to_json(document: object) -> str:
    return json.dumps(document, default=lambda value: float(value) if isinstance(value, Decimal) else str(value))


@pytest.mark.parametrize("seed", range(3))
def test_both_name_the_same_price_discount_and_amount(
    company: Company, db: Database, bc: BusinessCentral, seed: int
) -> None:
    luck = random.Random(seed)  # noqa: S311 - a test, not a secret
    fill(company, luck)
    questions = random_questions(db, luck)
    document = to_json(price_lists(db) | {"questions": questions})
    theirs = json.loads(call_lab(bc, "LabPrices_Calculate", {"priceLists": document})["value"])
    ours = [{name: float(value) for name, value in row.items()} for row in db.rows(ASK_SQL_SERVER, to_json(questions))]
    assert len(theirs) == len(questions)
    different = [
        {"question": question, "SQL Server": mine, "Business Central": answer}
        for question, mine, answer in zip(questions, ours, theirs, strict=True)
        if mine != answer
    ]
    assert different == []
    # The questions were worth asking: most of the answers come from a price line or a discount line.
    card_prices = {row["no"]: float(row["unitPrice"]) for row in price_lists(db)["items"]}
    changed = sum(
        answer["unitPrice"] != card_prices[question["itemNo"]] or answer["percent"] > 0
        for question, answer in zip(questions, theirs, strict=True)
    )
    assert changed > len(questions) / 2
