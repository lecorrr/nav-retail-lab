"""The same movements of goods in SQL Server and in a running Business Central, with their cost on its way into the
general ledger.

SQL Server posts it with sim.PostInventoryCost and compares with rpt.StockAgainstLedger. Business Central does both with
the code that Navision's batch job and its reconciliation come from. `make bc-test` runs this."""

from __future__ import annotations

import datetime as dt
import json
import random
from decimal import Decimal
from typing import Any

import pytest
from business_central import BusinessCentral
from conftest import SALE, TRANSFER, Company, Database, Row, to_json
from lab_transfer import call_lab

# The licence of the demo company takes dates from November to February only.
DAYS = [dt.date(2026, 12, 7) + dt.timedelta(days=number) for number in range(10)]
COMPARE_ON, POST_UP_TO = DAYS[5], DAYS[7]
ITEMS = [f"LAB{number:02}" for number in range(12)]
PURCHASE, SURPLUS, SHORTAGE = 0, 2, 3
# S008 has an account that nobody may post to, and S009 has none.
PLACES = ("CENTRAL", "S001", "TRANSIT", "S001", "CENTRAL", "S008", "S009")


@pytest.fixture
def bc() -> BusinessCentral:
    return BusinessCentral.from_environment()


@pytest.fixture
def books(company: Company, db: Database) -> Company:
    """The accounts of the simulated company, and what can be wrong with them."""
    for item in ITEMS:
        company.item(item)
    for code in ("S001", "S008"):
        company.location(code)
    company.insert("Location", {"Code": "TRANSIT", "Use As In-Transit": 1})
    db.run("EXEC sim.CreateAccounts")
    company.location("S009")
    company.insert("G_L Account", {"No_": "283", "Name": "Closed", "Blocked": 1})
    db.run("UPDATE nav.[Inventory Posting Setup] SET [Inventory Account] = N'283' WHERE [Location Code] = N'S008'")
    return company


def move_goods(books: Company, luck: random.Random) -> None:
    """Purchases, sales, transfers and corrections, and each of them backwards as well. Some goods cost nothing."""
    for _ in range(250):
        entry_type = luck.choice((PURCHASE, SALE, SALE, SURPLUS, SHORTAGE, TRANSFER, TRANSFER))
        usual_sign = {PURCHASE: 1, SALE: -1, SURPLUS: 1, SHORTAGE: -1}.get(entry_type, luck.choice((1, -1)))
        quantity = luck.randint(1, 9) * (usual_sign if luck.random() < 0.85 else -usual_sign)
        unit_cost = 0 if luck.random() < 0.05 else Decimal(luck.randint(50, 9999)) / 100
        books.post(
            luck.choice(PLACES),
            quantity,
            luck.choice(DAYS),
            item=luck.choice(ITEMS),
            entry_type=entry_type,
            cost=quantity * unit_cost,
        )


def company_for_business_central(db: Database) -> dict[str, Any]:
    """The accounts and the value entries. LAB in front of an account keeps it apart from those of the demo company."""
    tables = {
        "accounts": "SELECT N'LAB' + [No_] AS no, CAST([Blocked] AS bit) AS isBlocked FROM nav.[G_L Account]",
        "stockAccounts": """
            SELECT [Location Code] AS locationCode, [Invt_ Posting Group Code] AS postingGroup,
                N'LAB' + [Inventory Account] AS accountNo
            FROM nav.[Inventory Posting Setup]""",
        "otherAccounts": """
            SELECT [Gen_ Bus_ Posting Group] AS businessGroup, [Gen_ Prod_ Posting Group] AS productGroup,
                N'LAB' + NULLIF([COGS Account], N'') AS costOfGoodsSold,
                N'LAB' + NULLIF([Inventory Adjmt_ Account], N'') AS adjustment,
                N'LAB' + NULLIF([Direct Cost Applied Account], N'') AS directCost
            FROM nav.[General Posting Setup]""",
        "valueEntries": """
            SELECT [Item No_] AS itemNo, [Location Code] AS locationCode, CAST([Posting Date] AS date) AS postingDate,
                [Document No_] AS documentNo, [Item Ledger Entry Type] AS type, [Cost Amount (Actual)] AS costAmount,
                [Inventory Posting Group] AS postingGroup, [Gen_ Bus_ Posting Group] AS businessGroup,
                [Gen_ Prod_ Posting Group] AS productGroup
            FROM nav.[Value Entry] ORDER BY [Entry No_]""",
    }
    rows = {
        name: [{key: "" if value is None else value for key, value in row.items()} for row in db.rows(query)]
        for name, query in tables.items()
    }
    return rows | {"items": ITEMS, "postUpTo": POST_UP_TO, "compareOn": COMPARE_ON}


def key_of(entry: Row) -> tuple[Any, ...]:
    return tuple(entry[name] for name in ("accountNo", "postingDate", "description", "amount"))


@pytest.mark.parametrize("seed", range(3))
def test_both_make_the_same_entries_and_find_the_same_difference(
    books: Company, db: Database, bc: BusinessCentral, seed: int
) -> None:
    move_goods(books, random.Random(seed))  # noqa: S311 - a test, not a secret
    document = to_json(company_for_business_central(db))
    theirs = json.loads(
        call_lab(bc, "LabInventoryCost_PostAndCompare", {"companyInSqlServer": document})["value"], parse_float=Decimal
    )

    db.run("EXEC sim.PostInventoryCost @UpTo = %s", POST_UP_TO)
    entries = db.rows(
        "SELECT N'LAB' + [G_L Account No_] AS accountNo, CONVERT(char(10), [Posting Date], 126) AS postingDate,"
        " [Description] AS description, [Amount] AS amount FROM nav.[G_L Entry]"
    )
    assert sorted(map(key_of, entries)) == sorted(map(key_of, theirs["entries"]))
    waiting = db.rows(
        "SELECT v.[Document No_] AS document FROM nav.[Post Value Entry to G_L] AS q"
        " INNER JOIN nav.[Value Entry] AS v ON v.[Entry No_] = q.[Value Entry No_]"
    )
    assert {row["document"] for row in waiting} == set(theirs["waiting"])

    report = db.rows("EXEC rpt.StockAgainstLedger %s", COMPARE_ON)
    assert {f"LAB{row['AccountNo']}": row["Balance"] for row in report if row["Balance"]} == theirs["balances"]
    assert sum(row["StockValue"] for row in report) == theirs["stockValue"]
    assert sum(row["Difference"] for row in report) == -theirs["ledgerMinusStock"]
    # There was something to find: every kind of entry, and goods without an account.
    assert len({entry["accountNo"] for entry in entries}) == 7
    assert theirs["ledgerMinusStock"] != 0
