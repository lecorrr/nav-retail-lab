"""Cost on its way into the general ledger, and the report that compares the stock with it."""

from __future__ import annotations

import datetime as dt
from collections import defaultdict
from decimal import Decimal
from typing import Any

import pytest
from conftest import SALE, TRANSFER, Company, Database, Row
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st

JUNE_1 = dt.date(2026, 6, 1)
DAY = dt.timedelta(days=1)
CAUSES = {
    "not posted": "NotPosted",
    "other day": "OtherDay",
    "other account": "OtherAccount",
    "posted directly": "PostedDirectly",
    "broken": "Broken",
}
PLACES = ("CENTRAL", "S001", "TRANSIT")
STOCK_ACCOUNTS = ("281", "282", "287")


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


def by_hand(company: Company, account: str, amount: int, on: dt.date) -> None:
    company.insert(
        "G_L Entry",
        {
            "Entry No_": company.db.value("SELECT COALESCE(MAX([Entry No_]), 0) + 1 FROM nav.[G_L Entry]"),
            "G_L Account No_": account,
            "Posting Date": on,
            "Document No_": "ACT-1",
            "User ID": "ANNA",
            "Description": "Shortage",
            "Amount": amount,
        },
    )


def compare(db: Database, on: dt.date) -> dict[str, Row]:
    """The report by account. Whatever it says, the causes add up to the difference, and the list of the causes has the
    same amounts."""
    report = {row["AccountNo"]: row for row in db.rows("EXEC rpt.StockAgainstLedger %s", on)}
    listed: dict[tuple[str, str], Decimal] = defaultdict(Decimal)
    for row in db.rows("EXEC rpt.LedgerDifferences %s", on):
        listed[row["AccountNo"], row["Cause"]] += row["Amount"]
    for account, row in report.items():
        assert row["Difference"] == row["StockValue"] - row["Balance"] == sum(row[name] for name in CAUSES.values())
        for cause, name in CAUSES.items():
            assert row[name] == listed.pop((account, cause), 0)
    assert not listed
    return report


def causes(db: Database, on: dt.date) -> dict[str, dict[str, Decimal]]:
    """What the report explains, without the accounts that agree."""
    report = {
        account: {cause: row[name] for cause, name in CAUSES.items() if row[name]}
        for account, row in compare(db, on).items()
    }
    return {account: found for account, found in report.items() if found}


def details(db: Database, on: dt.date) -> list[tuple[Any, ...]]:
    """Every difference with its account, its place, the other account, day or reference, and the amount."""
    return [
        (
            row["AccountNo"],
            row["LocationCode"],
            row["OtherAccountNo"] or row["OtherDay"] or row["Reference"],
            row["Amount"],
        )
        for row in db.rows("EXEC rpt.LedgerDifferences %s", on)
    ]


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


def test_books_that_agree(books: Company, db: Database) -> None:
    books.post("CENTRAL", 10, JUNE_1)
    books.post("S001", 4, JUNE_1)
    books.post("S001", -1, JUNE_1 + DAY)
    post_cost(db)
    assert causes(db, JUNE_1 + DAY) == {}
    report = compare(db, JUNE_1)
    assert {account: row["StockValue"] for account, row in report.items()} == {"281": 100, "282": 40, "287": 0}
    assert report["282"]["AccountName"] == "Товари в торгівлі"


def test_cost_that_waits_for_the_job(books: Company, db: Database) -> None:
    books.post("CENTRAL", 10, JUNE_1)
    post_cost(db)
    books.post("CENTRAL", -3, JUNE_1 + DAY)
    assert causes(db, JUNE_1) == {}
    assert causes(db, JUNE_1 + DAY) == {"281": {"not posted": -30}}
    assert details(db, JUNE_1 + DAY) == [("281", "CENTRAL", None, -30)]


def test_cost_that_was_posted_on_another_day(books: Company, db: Database) -> None:
    books.post("CENTRAL", 10, JUNE_1)
    post_cost(db, posting_date=JUNE_1 + DAY)
    assert details(db, JUNE_1) == [("281", "CENTRAL", JUNE_1 + DAY, 100)]
    assert causes(db, JUNE_1 + DAY) == {}
    books.post("CENTRAL", 5, JUNE_1 + 3 * DAY)
    post_cost(db, posting_date=JUNE_1 + 2 * DAY)
    assert details(db, JUNE_1 + 2 * DAY) == [("281", "CENTRAL", JUNE_1 + 3 * DAY, -50)]
    assert causes(db, JUNE_1 + 3 * DAY) == {}


def test_a_place_that_got_another_account(books: Company, db: Database) -> None:
    books.post("S001", 10, JUNE_1)
    post_cost(db)
    db.run("UPDATE nav.[Inventory Posting Setup] SET [Inventory Account] = '281' WHERE [Location Code] = 'S001'")
    books.post("S001", -2, JUNE_1 + DAY)
    post_cost(db)
    # No place has the old account any more, and what is left on it still shows.
    assert details(db, JUNE_1 + DAY) == [
        ("281", "S001", "282", 100),
        ("282", "S001", "281", -100),
    ]


def test_an_item_that_got_another_posting_group(books: Company, db: Database) -> None:
    books.item("1002")
    books.insert(
        "Inventory Posting Setup",
        {"Location Code": "S001", "Invt_ Posting Group Code": "GIFTS", "Inventory Account": "287"},
    )
    books.post("S001", 10, JUNE_1)
    books.post("S001", 7, JUNE_1, item="1002")
    post_cost(db)
    db.run("UPDATE nav.[Item] SET [Inventory Posting Group] = 'GIFTS' WHERE [No_] = '1002'")
    # Both items are in one entry of the general ledger, and only one of them belongs elsewhere.
    assert causes(db, JUNE_1) == {"282": {"other account": -70}, "287": {"other account": 70}}


def test_an_entry_that_somebody_made_by_hand(books: Company, db: Database) -> None:
    books.post("S001", 10, JUNE_1)
    post_cost(db)
    by_hand(books, "282", -25, JUNE_1 + DAY)
    by_hand(books, "947", 25, JUNE_1 + DAY)  # not an account of goods, so not in the report
    assert causes(db, JUNE_1) == {}
    assert details(db, JUNE_1 + DAY) == [("282", "", "ACT-1, ANNA: Shortage", 25)]


def test_an_entry_by_hand_on_an_account_that_no_place_has_any_more(books: Company, db: Database) -> None:
    books.post("S001", 10, JUNE_1)
    post_cost(db)
    db.run("UPDATE nav.[Inventory Posting Setup] SET [Inventory Account] = '281' WHERE [Location Code] = 'S001'")
    by_hand(books, "282", -25, JUNE_1)
    assert causes(db, JUNE_1) == {
        "281": {"other account": 100},
        "282": {"other account": -100, "posted directly": 25},
    }


def test_goods_without_an_account(books: Company, db: Database) -> None:
    books.location("S002")
    books.post("S002", 10, JUNE_1)
    report = compare(db, JUNE_1)
    assert (report[""]["StockValue"], report[""]["NotPosted"]) == (100, 100)
    assert details(db, JUNE_1) == [("", "S002", None, 100)]


def test_goods_that_have_lost_their_account(books: Company, db: Database) -> None:
    books.post("S001", 10, JUNE_1)
    post_cost(db)
    db.run("DELETE FROM nav.[Inventory Posting Setup] WHERE [Location Code] = 'S001'")
    assert details(db, JUNE_1) == [("", "S001", "282", 100), ("282", "S001", None, -100)]


def test_ledgers_that_contradict_each_other(books: Company, db: Database) -> None:
    books.post("S001", 10, JUNE_1)
    post_cost(db)
    db.run("UPDATE nav.[G_L Entry] SET [Amount] = 90 WHERE [G_L Account No_] = '282'")
    [(account, place, entry, amount)] = details(db, JUNE_1)
    assert (account, place, amount) == ("282", "", 10)
    assert entry.startswith("COST-260601, LAB: Inventory - Direct Cost Applied, S001,")
    db.run("UPDATE nav.[G_L Entry] SET [Amount] = 100 WHERE [G_L Account No_] = '282'")
    books.post("S001", 1, JUNE_1)
    db.run("UPDATE nav.[Value Entry] SET [Cost Posted to G_L] = [Cost Amount (Actual)]")
    assert details(db, JUNE_1) == [("282", "S001", None, 10)]


# What can happen to the books, in any order: goods move, the job runs, the setup or an item card changes, and somebody
# posts by hand. Days are counted from the first of June.
DAYS = st.integers(0, 5)
ITEMS = ("1001", "1002")
GROUPS = ("RESALE", "GIFTS")
EVENTS = st.lists(
    st.one_of(
        st.tuples(st.just("goods"), st.sampled_from(PLACES), st.sampled_from(ITEMS), DAYS, st.booleans()),
        st.tuples(st.just("job"), st.none() | DAYS, st.none() | DAYS),
        st.tuples(st.just("setup"), st.sampled_from(PLACES), st.sampled_from(GROUPS), st.sampled_from(STOCK_ACCOUNTS)),
        st.tuples(st.just("card"), st.sampled_from(ITEMS), st.sampled_from(GROUPS)),
        st.tuples(st.just("hand"), st.sampled_from(STOCK_ACCOUNTS), DAYS, st.integers(1, 500)),
    ),
    min_size=3,
    max_size=14,
)


class Twins:
    """The same books twice, in the database and in plain Python, where every value entry knows what became of it."""

    def __init__(self, db: Database) -> None:
        db.clear()
        self.db, self.company = db, Company(db)
        for item in ITEMS:
            self.company.item(item)
        for place in PLACES:
            self.company.insert("Location", {"Code": place, "Use As In-Transit": int(place == "TRANSIT")})
        db.run("EXEC sim.CreateAccounts")
        db.run(
            "INSERT INTO nav.[Inventory Posting Setup]"
            " ([Location Code], [Invt_ Posting Group Code], [Inventory Account])"
            " SELECT [Location Code], N'GIFTS', [Inventory Account] FROM nav.[Inventory Posting Setup]"
        )
        self.accounts = {
            (place, group): account for place, account in zip(PLACES, STOCK_ACCOUNTS, strict=True) for group in GROUPS
        }
        self.groups = dict.fromkeys(ITEMS, "RESALE")
        self.goods_entries: list[Row] = []
        self.hand_entries: list[tuple[str, int, int]] = []

    def goods(self, place: str, item: str, day: int, incoming: bool) -> None:
        quantity = len(self.goods_entries) + 1
        quantity = quantity if incoming else -quantity
        entry_no = self.company.post(place, quantity, JUNE_1 + day * DAY, item=item, entry_type=TRANSFER)
        group = self.groups[item]
        self.db.run(
            "UPDATE nav.[Value Entry] SET [Inventory Posting Group] = %s WHERE [Entry No_] = %s", group, entry_no
        )
        self.goods_entries.append({"place": place, "item": item, "group": group, "day": day, "cost": 10 * quantity})

    def job(self, up_to: int | None, posting_day: int | None) -> None:
        up_to_date, posting_date = (None if day is None else JUNE_1 + day * DAY for day in (up_to, posting_day))
        post_cost(self.db, up_to_date, posting_date)
        for entry in self.goods_entries:
            if "account" not in entry and (up_to is None or entry["day"] <= up_to):
                entry["account"] = self.accounts[entry["place"], entry["group"]]
                entry["posted_on"] = entry["day"] if posting_day is None else posting_day

    def setup(self, place: str, group: str, account: str) -> None:
        self.db.run(
            "UPDATE nav.[Inventory Posting Setup] SET [Inventory Account] = %s"
            " WHERE [Location Code] = %s AND [Invt_ Posting Group Code] = %s",
            account,
            place,
            group,
        )
        self.accounts[place, group] = account

    def card(self, item: str, group: str) -> None:
        self.db.run("UPDATE nav.[Item] SET [Inventory Posting Group] = %s WHERE [No_] = %s", group, item)
        self.groups[item] = group

    def hand(self, account: str, day: int, amount: int) -> None:
        by_hand(self.company, account, amount, JUNE_1 + day * DAY)
        self.hand_entries.append((account, day, amount))

    def causes(self, day: int) -> dict[str, dict[str, int]]:
        found: dict[tuple[str, str], int] = defaultdict(int)
        for entry in self.goods_entries:
            belongs, cost = self.accounts[entry["place"], self.groups[entry["item"]]], entry["cost"]
            in_stock, in_ledger = entry["day"] <= day, entry.get("posted_on", 99) <= day
            if "account" not in entry:
                found[belongs, "not posted"] += cost if in_stock else 0
            else:
                cause = "other account" if in_stock and in_ledger else "other day"
                found[belongs, cause] += cost if in_stock else 0
                found[entry["account"], cause] -= cost if in_ledger else 0
        for account, on, amount in self.hand_entries:
            found[account, "posted directly"] -= amount if on <= day else 0
        explained: dict[str, dict[str, int]] = defaultdict(dict)
        for (account, cause), total in found.items():
            if total:
                explained[account][cause] = total
        return dict(explained)


@settings(max_examples=40, deadline=None, suppress_health_check=[HealthCheck.function_scoped_fixture])
@given(events=EVENTS, day=DAYS)
def test_every_kopeck_of_the_difference_is_explained(db: Database, events: list[tuple[Any, ...]], day: int) -> None:
    books = Twins(db)
    for event, *details_of_it in events:
        getattr(books, event)(*details_of_it)
    assert causes(db, JUNE_1 + day * DAY) == books.causes(day)
