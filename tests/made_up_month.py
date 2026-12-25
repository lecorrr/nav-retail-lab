"""The figures of a small November, for the tests of the workbook and the page."""

from __future__ import annotations

import datetime as dt
from decimal import Decimal

import words
from conftest import Row
from figures import Figures, Month, Period

NOVEMBER, OCTOBER = Month(2026, 11), Month(2026, 10)


def whole(month: Month) -> Period:
    return Period(month, month.last)


def margin(name: str, before: int, *effects: int) -> Row:
    """A line of rpt.MarginChange. Every hryvnia of margin comes with four of sales."""
    now = before + sum(effects)
    return {
        "Code": name.upper(),
        "Name": name,
        "SalesBefore": Decimal(4 * before),
        "MarginBefore": Decimal(before),
        "SalesNow": Decimal(4 * now),
        "MarginNow": Decimal(now),
        "Change": Decimal(now - before),
    } | dict(zip(words.EFFECTS, map(Decimal, effects), strict=True))


def aged(name: str, *parts: int) -> Row:
    """A line of rpt.AgedStock."""
    ages = dict(zip(words.AGES, map(Decimal, parts), strict=True))
    return {
        "Code": name.upper(),
        "Name": name,
        "Quantity": Decimal(10),
        "CostAmount": sum(ages.values(), Decimal(0)),
        "AverageDays": Decimal("33.3"),
    } | ages


def account(number: str, stock: int, *causes: int) -> Row:
    """A line of rpt.StockAgainstLedger."""
    return {
        "AccountNo": number,
        "AccountName": f"Account {number}",
        "StockValue": Decimal(stock),
        "Balance": Decimal(stock - sum(causes)),
        "Difference": Decimal(sum(causes)),
    } | dict(zip(words.CAUSES, map(Decimal, causes), strict=True))


def item(name: str, letters: str, sales: int, stock: int) -> Row:
    """A line of rpt.AbcXyz."""
    return {
        "ItemNo": name,
        "ItemDescription": name,
        "ItemCategoryCode": "TOYS",
        "Abc": letters[0],
        "Xyz": letters[1:],
        "SoldQty": Decimal(sales),
        "SalesAmount": Decimal(sales),
        "MarginAmount": Decimal(sales) / 4,
        "SharePercent": Decimal(1),
        "UpToHerePercent": Decimal(1),
        "WeeklyQty": Decimal(1),
        "VariationPercent": Decimal(12),
        "Weeks": 26,
        "StockValue": Decimal(stock),
    }


def made_up_month() -> Figures:
    changes = [
        margin("Diapers", 900, -500, -100, 20, 0, 0),
        margin("Food", 300, 0, 0, 0, 0, 0),
        margin("Toys", 2000, 10, -50, 700, 30, -90),
    ]
    return Figures(
        now=whole(NOVEMBER),
        before=whole(OCTOBER),
        read_at=dt.datetime(2026, 12, 1, 8, 30, tzinfo=dt.UTC),
        margin={"category": changes, "store": changes, "item": changes},
        turnover=[
            {
                "ItemCategoryCode": "TOYS",
                "ItemCategoryName": "Toys",
                "OpeningValue": Decimal(900),
                "ClosingValue": Decimal(1000),
                "AverageValue": Decimal(950),
                "CostOfGoodsSold": Decimal(1900),
            }
        ],
        classes=[item("Bear", "AX", 800, 100), item("Kite", "BZ", 200, 800), item("Drum", "N", 0, 100)],
        aged={
            "category": [aged("Food", 60, 40, 0, 0, 0), aged("Toys", 440, 260, 100, 75, 25)],
            "store": [aged("Kyiv", 500, 300, 100, 75, 25)],
        },
        oldest=[
            {
                "LocationCode": "S001",
                "ItemNo": "Kite",
                "ItemDescription": "Kite",
                "Quantity": Decimal(2),
                "CostAmount": Decimal(100),
                "Days": 400,
                "ArrivedOn": dt.date(2025, 10, 27),
                "HereSince": dt.date(2025, 11, 3),
                "LastSold": None,
                "SoldIn90Days": Decimal(0),
                "BestStore": "S002",
                "SoldThere": Decimal(3),
            }
        ],
        accounts=[account("281", 700, 0, 0, 0, 0, 0), account("282", 300, 5, 100, 0, -3, 0)],
        differences=[
            {
                "Cause": "posted directly",
                "AccountNo": "282",
                "LocationCode": "S001",
                "FirstDay": dt.date(2026, 11, 30),
                "LastDay": dt.date(2026, 11, 30),
                "Amount": Decimal(-3),
                "OtherAccountNo": None,
                "OtherDay": None,
                "Reference": "ACT-1, ANNA: Surplus",
            }
        ],
    )
