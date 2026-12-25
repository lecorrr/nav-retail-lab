"""ops.CheckLedgers: silent on a healthy ledger, and it names each kind of damage."""

from __future__ import annotations

import datetime as dt
from decimal import Decimal

import pymssql
import pytest
from conftest import TRANSFER, Company, Database

JUNE_1 = dt.date(2026, 6, 1)
DAY = dt.timedelta(days=1)


@pytest.fixture
def healthy(company: Company) -> Company:
    company.post("CENTRAL", 10, JUNE_1)
    company.post("CENTRAL", -4, JUNE_1 + DAY)
    return company


def problems(db: Database) -> list[tuple[str, str, str]]:
    return [(row["Problem"], row["LocationCode"], row["Reference"]) for row in db.rows("EXEC ops.CheckLedgers")]


def test_a_healthy_ledger_has_no_findings(healthy: Company, db: Database) -> None:
    assert problems(db) == []


def test_a_script_can_ask_for_an_error(healthy: Company, db: Database) -> None:
    db.run("EXEC ops.CheckLedgers @FailOnFinding = 1")
    db.run("DELETE FROM nav.[Value Entry] WHERE [Entry No_] = 2")
    with pytest.raises(pymssql.Error, match="broken entries"):
        db.run("EXEC ops.CheckLedgers @FailOnFinding = 1")


def test_stock_below_zero(healthy: Company, db: Database) -> None:
    # Six were left. Two sales took eight, a day before more came in: the total is right, the day is not.
    healthy.post("CENTRAL", -4, JUNE_1 + 2 * DAY)
    healthy.post("CENTRAL", -4, JUNE_1 + 2 * DAY)
    healthy.post("CENTRAL", 8, JUNE_1 + 3 * DAY)
    assert problems(db) == [("negative stock", "CENTRAL", "2026-06-03")]


def test_a_day_is_judged_at_its_end(healthy: Company, db: Database) -> None:
    # The sale was entered in the morning, the goods that covered it in the evening.
    healthy.post("CENTRAL", -20, JUNE_1 + 2 * DAY)
    healthy.post("CENTRAL", 20, JUNE_1 + 2 * DAY)
    assert problems(db) == []


def test_remaining_quantity_that_is_not_the_stock(healthy: Company, db: Database) -> None:
    db.run("UPDATE nav.[Item Ledger Entry] SET [Remaining Quantity] = 5 WHERE [Entry No_] = 1")
    assert problems(db) == [("remaining quantity", "CENTRAL", "")]


def test_an_entry_without_its_value(healthy: Company, db: Database) -> None:
    db.run("DELETE FROM nav.[Value Entry] WHERE [Entry No_] = 2")
    assert problems(db) == [("quantity without value entry", "CENTRAL", "2")]


def test_a_value_entry_without_its_ledger_entry(healthy: Company, db: Database) -> None:
    healthy.insert(
        "Value Entry",
        {
            "Entry No_": 3,
            "Item No_": "1001",
            "Location Code": "CENTRAL",
            "Posting Date": JUNE_1,
            "Item Ledger Entry No_": 999,
            "Item Ledger Entry Quantity": 5,
            "Cost Amount (Actual)": 50,
        },
    )
    # Six are in stock, and the report says eleven.
    [row] = db.rows("EXEC rpt.StockOnDate @OnDate = '20260630'")
    assert row["Quantity"] == 11
    assert problems(db) == [("value entry without ledger entry", "CENTRAL", "3")]


@pytest.mark.parametrize("field", ["Item No_", "Variant Code", "Location Code"])
def test_a_value_entry_for_other_goods_than_its_ledger_entry(healthy: Company, db: Database, field: str) -> None:
    db.run(f"UPDATE nav.[Value Entry] SET [{field}] = N'OTHER' WHERE [Entry No_] = 2")
    assert [problem for problem, *_ in problems(db)] == ["value entry without ledger entry"]


def test_value_left_where_there_is_no_stock(healthy: Company, db: Database) -> None:
    healthy.location("S001")
    healthy.post("S001", 2, JUNE_1, cost=20)
    healthy.post("S001", -2, JUNE_1, cost=-19)
    assert problems(db) == [("value without stock", "S001", "")]


def test_a_transfer_that_loses_goods(healthy: Company, db: Database) -> None:
    entry = healthy.post("CENTRAL", -1, JUNE_1 + DAY, entry_type=TRANSFER)
    assert problems(db) == [("transfer out of balance", "", f"DOC{entry}/0")]


@pytest.mark.parametrize("missing", ["item", "location"])
def test_entries_of_something_that_does_not_exist(healthy: Company, db: Database, missing: str) -> None:
    location, item = ("CENTRAL", "GONE") if missing == "item" else ("GONE", "1001")
    entry = healthy.post(location, 1, JUNE_1, item=item)
    assert problems(db) == [("unknown item or location", location, str(entry))]


@pytest.fixture
def posted(healthy: Company, db: Database) -> Company:
    """The same two entries, with their cost in the general ledger: entries 1 and 2 for the first, 3 and 4 for the
    second."""
    db.run("EXEC sim.CreateAccounts")
    db.run("EXEC sim.PostInventoryCost")
    return healthy


def test_books_with_a_general_ledger_have_no_findings(posted: Company, db: Database) -> None:
    assert db.value("SELECT COUNT(*) FROM nav.[G_L Entry]") == 4
    assert problems(db) == []


@pytest.mark.parametrize("amount", [7, -7])
def test_a_general_ledger_that_does_not_add_up(posted: Company, db: Database, amount: int) -> None:
    posted.insert(
        "G_L Entry",
        {"Entry No_": 5, "G_L Account No_": "281", "Posting Date": JUNE_1, "Document No_": "X", "Amount": amount},
    )
    assert problems(db) == [("general ledger out of balance", "", "X 2026-06-01")]


@pytest.mark.parametrize("factor", [2, Decimal("0.5")])
def test_a_cost_posting_that_somebody_changed(posted: Company, db: Database, factor: Decimal) -> None:
    # On both sides, so that the ledger still adds up.
    db.run("UPDATE nav.[G_L Entry] SET [Amount] = %s * [Amount] WHERE [Entry No_] IN (3, 4)", factor)
    assert problems(db) == [("cost posting with another amount", "", number) for number in ("3", "4")]


def test_cost_that_is_called_posted_and_is_not(posted: Company, db: Database) -> None:
    db.run("DELETE FROM nav.[G_L - Item Ledger Relation] WHERE [Value Entry No_] = 2")
    assert problems(db) == [("posted cost without an entry", "CENTRAL", "2")]


def test_cost_that_nobody_will_post(healthy: Company, db: Database) -> None:
    db.run("DELETE FROM nav.[Post Value Entry to G_L] WHERE [Value Entry No_] = 2")
    assert problems(db) == [("cost neither posted nor waiting", "CENTRAL", "2")]
