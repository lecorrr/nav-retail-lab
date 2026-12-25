"""Cost on its way into the general ledger."""

from __future__ import annotations

import datetime as dt
from typing import Any

import pytest
from conftest import SALE, TRANSFER, Company, Database

JUNE_1 = dt.date(2026, 6, 1)
DAY = dt.timedelta(days=1)


@pytest.fixture
def books(company: Company, db: Database) -> Company:
    """A warehouse, a store and the road between them, with the accounts of the simulated company."""
    company.location("S001")
    company.insert("Location", {"Code": "TRANSIT", "Use As In-Transit": 1})
    db.run("EXEC sim.CreateAccounts")
    return company


def post_cost(db: Database, up_to: dt.date | None = None, posting_date: dt.date | None = None) -> None:
    db.run("EXEC sim.PostInventoryCost @UpTo = %s, @PostingDate = %s", up_to, posting_date)


def entries(db: Database) -> list[tuple[Any, ...]]:
    """Account, day of June and amount of every entry in the general ledger."""
    rows = db.rows(
        "SELECT [G_L Account No_] AS account, [Posting Date] AS day, [Amount] AS amount FROM nav.[G_L Entry]"
    )
    return [(row["account"], row["day"].day, row["amount"]) for row in rows]


def test_each_kind_of_movement_has_its_accounts(books: Company, db: Database) -> None:
    books.post("CENTRAL", 10, JUNE_1)
    books.post("CENTRAL", -4, JUNE_1 + DAY, entry_type=TRANSFER)
    books.post("TRANSIT", 4, JUNE_1 + DAY, entry_type=TRANSFER)
    books.post("TRANSIT", -4, JUNE_1 + 2 * DAY, entry_type=TRANSFER)
    books.post("S001", 4, JUNE_1 + 2 * DAY, entry_type=TRANSFER)
    books.post("S001", -1, JUNE_1 + 3 * DAY)
    post_cost(db)
    assert sorted(entries(db), key=lambda entry: entry[1]) == [
        ("281", 1, 100),
        ("6319", 1, -100),
        ("281", 2, -40),
        ("2899", 2, 40),
        ("287", 2, 40),
        ("2899", 2, -40),
        ("282", 3, 40),
        ("2899", 3, -40),
        ("287", 3, -40),
        ("2899", 3, 40),
        ("282", 4, -10),
        ("902", 4, 10),
    ]


def test_a_day_is_added_up_by_place_and_sign(books: Company, db: Database) -> None:
    books.post("S001", 9, JUNE_1)
    books.post("S001", -1, JUNE_1 + DAY)
    books.post("S001", -2, JUNE_1 + DAY)
    books.post("S001", 1, JUNE_1 + DAY, entry_type=SALE)  # a customer brought something back
    books.post("S001", -1, JUNE_1 + 2 * DAY)
    post_cost(db)
    assert [entry for entry in entries(db) if entry[0] == "902"] == [("902", 2, 30), ("902", 2, -10), ("902", 3, 10)]


def test_the_job_takes_what_waits_and_nothing_twice(books: Company, db: Database) -> None:
    books.post("CENTRAL", 10, JUNE_1)
    books.post("CENTRAL", 5, JUNE_1 + DAY)
    [message] = db.messages("EXEC sim.PostInventoryCost @UpTo = %s", JUNE_1)
    assert message == "cost of 1 value entries posted, 1 still wait"
    assert db.messages("EXEC sim.PostInventoryCost") == ["cost of 1 value entries posted, 0 still wait"]
    assert db.messages("EXEC sim.PostInventoryCost") == ["cost of 0 value entries posted, 0 still wait"]
    assert [amount for account, _, amount in entries(db) if account == "281"] == [100, 50]


@pytest.mark.parametrize(("posted", "rest"), [(100, []), (60, [("281", 1, 40), ("6319", 1, -40)])])
def test_what_is_posted_already_is_not_posted_again(books: Company, db: Database, posted: int, rest: list[Any]) -> None:
    books.post("CENTRAL", 10, JUNE_1)
    db.run("UPDATE nav.[Value Entry] SET [Cost Posted to G_L] = %s", posted)
    post_cost(db)
    assert sorted(entries(db)) == rest


@pytest.mark.parametrize(
    "hole",
    [
        "UPDATE nav.[Inventory Posting Setup] SET [Location Code] = 'S999' WHERE [Location Code] = 'S001'",
        "UPDATE nav.[G_L Account] SET [Blocked] = 1 WHERE [No_] = '282'",
        "UPDATE nav.[G_L Account] SET [Blocked] = 1 WHERE [No_] = '6319'",
    ],
    ids=["no account in the setup", "account blocked", "other account blocked"],
)
def test_cost_that_cannot_be_posted_waits(books: Company, db: Database, hole: str) -> None:
    books.post("S001", 1, JUNE_1)
    db.run(hole)
    post_cost(db)
    assert entries(db) == []
    assert db.value("SELECT COUNT(*) FROM nav.[Post Value Entry to G_L]") == 1
