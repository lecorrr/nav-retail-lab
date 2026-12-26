"""What the tills send, when a day is complete, and the receipts against the ledger."""

from __future__ import annotations

import datetime as dt
from collections import defaultdict
from decimal import Decimal
from typing import Any

import pymssql
import pytest
from conftest import Company, Database, Row, at_once
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st
from made_up_till import Line, Till, binary, open_till, package, send, send_package

JUNE_1 = dt.date(2026, 6, 1)
DAY = dt.timedelta(days=1)
TABLES = ("till.Document", "till.Receipt", "till.ReceiptLine", "till.ZReport")


@pytest.fixture
def stores(company: Company, db: Database) -> Company:
    for code in ("S001", "S002"):
        company.location(code)
    for item in ("1002", "1003"):
        company.item(item)
    return company


def stored(db: Database) -> dict[str, list[tuple[Any, ...]]]:
    """Everything that the tills have sent, without the time at which it came."""
    return {
        table: [
            tuple(value for name, value in row.items() if name != "TakenAt")
            for row in db.rows(f"SELECT * FROM {table} ORDER BY RegisterNo, DocumentNo")
        ]
        for table in TABLES
    }


def problems(db: Database, first: dt.date, last: dt.date) -> dict[tuple[str, int, int], str]:
    """Store, till and day of June with what is wrong with it."""
    rows = db.rows("SELECT * FROM till.DayOfRegister(%s, %s) WHERE Problem IS NOT NULL", first, last)
    return {(row["LocationCode"], row["DeskNo"], row["Day"].day): row["Problem"] for row in rows}


def test_a_receipt_is_stored_with_its_goods_and_what_was_paid(stores: Company, db: Database) -> None:
    till = open_till(db)
    till.sell(Line("1001", 2, Decimal("35.35"), 20, 5), Line("1002", Decimal("0.345"), 100, 7), cash=True)
    till.take_back(Line("1003", 1, 50, 0), sold_on=JUNE_1 - DAY)
    assert send(db, till) == (2, 0)
    [sale, back] = db.rows("SELECT * FROM till.Receipt ORDER BY DocumentNo")
    # 135.35 becomes 135.50, because there is nothing smaller than 50 kopecks.
    assert (sale["Amount"], sale["Rounding"], sale["CashAmount"], sale["CardAmount"]) == (
        Decimal("135.35"),
        Decimal("0.15"),
        Decimal("135.50"),
        0,
    )
    assert (sale["IsReturn"], sale["SoldOn"]) == (False, JUNE_1)
    assert (back["IsReturn"], back["SoldOn"], back["CardAmount"]) == (True, JUNE_1 - DAY, 50)
    lines = db.rows("SELECT ItemNo, Quantity, Amount, VatRate FROM till.ReceiptLine ORDER BY DocumentNo, Position")
    assert [tuple(line.values()) for line in lines] == [
        ("1001", 2, Decimal("35.35"), 20),
        ("1002", Decimal("0.345"), 100, 7),
        ("1003", 1, 50, 0),
    ]


def test_a_z_report_has_sales_and_returns_apart(stores: Company, db: Database) -> None:
    till = open_till(db)
    till.sell(Line("1001", 1, Decimal("99.70")), cash=True)
    till.sell(Line("1001", 1, 120))
    till.take_back(Line("1001", 1, 60))
    till.close()
    send(db, till)
    [report] = db.rows("SELECT * FROM till.ZReport")
    assert (report["SalesCount"], report["SalesAmount"], report["SalesRounding"], report["SalesVat"]) == (
        2,
        Decimal("219.70"),
        Decimal("-0.20"),
        Decimal("36.62"),
    )
    assert (report["ReturnsCount"], report["ReturnsAmount"], report["ReturnsVat"]) == (1, 60, 10)


@given(st.data())
@settings(max_examples=25, deadline=None, suppress_health_check=[HealthCheck.function_scoped_fixture])
def test_it_does_not_matter_how_often_and_in_what_order_documents_come(
    stores: Company, db: Database, data: st.DataObject
) -> None:
    for table in (*reversed(TABLES), "till.Register"):
        db.run(f"DELETE FROM {table}")
    till = open_till(db)
    till.note()
    till.sell(Line("1001"), Line("1002", 2, 50), cash=True)
    till.sell(Line("1001"))
    till.cancel()
    till.take_back(Line("1002", 1, 25))
    till.close()
    numbers = list(till.issued)
    parts = data.draw(st.lists(st.lists(st.sampled_from(numbers), min_size=1, max_size=4), max_size=6))
    seen: set[int] = set()
    for part in [*parts, numbers]:
        new = set(part) - seen
        assert send(db, till, part) == (len(new), len(part) - len(new))
        seen |= new
    assert [row[1] for row in stored(db)["till.Document"]] == numbers
    assert problems(db, JUNE_1, JUNE_1) == {}
    everything = stored(db)
    assert send(db, till) == (0, len(numbers))
    assert stored(db) == everything


def test_two_connections_with_the_same_package_store_it_once(stores: Company, db: Database) -> None:
    till = open_till(db)
    for _ in range(20):
        till.sell(Line("1001"), Line("1002"))
    statement = f"EXEC till.TakeDocuments {binary(package(list(till.issued.values())))}"
    assert at_once([lambda connection: connection.run(statement)] * 4) == []
    assert db.value("SELECT COUNT(*) FROM till.ReceiptLine") == 40


def test_a_number_that_comes_with_another_content_is_refused_with_its_package(stores: Company, db: Database) -> None:
    till = open_till(db)
    till.sell(Line("1001"))
    send(db, till)
    other = Till(till.register_no)
    other.sell(Line("1001", 1, 130))
    other.sell(Line("1002"))
    before = stored(db)
    with pytest.raises(pymssql.Error, match="Document 1 of till 4000000011 has come before, and said something else"):
        send(db, other)
    again = Till(till.register_no, 1)
    again.sell(Line("1001"))
    with pytest.raises(pymssql.Error, match=r"Document 2 .* said something else"):
        send_package(db, package([other.issued[2], again.issued[2]]))
    assert stored(db) == before


def test_what_cannot_be_right_is_refused(stores: Company, db: Database) -> None:
    till, neighbour = open_till(db), open_till(db, desk=2)
    till.sell(Line("1001"))
    neighbour.sell(Line("1001"))
    receipt = till.issued[1]
    stranger = Till(4_000_000_999)
    stranger.sell(Line("1001"))
    without_day = Till(till.register_no, 1)
    without_day.take_back(Line("1001"))
    for content, mistake in {
        package([]): "the documents of one till, and at least one",
        package([receipt, neighbour.issued[1]]): "the documents of one till, and at least one",
        package([stranger.issued[1]]): "no till with the number 4000000999",
        package([receipt.replace(b"<DOCTYPE>0<", b"<DOCTYPE>4<")]): "Document 1 .* of a kind that no shop issues",
        package([without_day.issued[2].replace(b"ORDERRETDATE", b"ORDERNOTE")]): "a return without the day of the sale",
        package([receipt.replace(b"<COST>120.00<", b"<COST>119.99<")]): "its lines make 119.99, its total is 120.00",
        package([receipt.replace(b"CHECKBODY", b"NOTES")]): "its lines make 0.00, its total is 120.00",
        package([receipt.replace(b"</PAYFORMNM><SUM>120.00<", b"</PAYFORMNM><SUM>12.00<")]): "and 12.00 was paid",
    }.items():
        with pytest.raises(pymssql.Error, match=mistake):
            send_package(db, content)
    assert stored(db) == {table: [] for table in TABLES}


def test_the_program_in_a_store_sends_documents_and_can_do_nothing_else(stores: Company, db: Database) -> None:
    till = open_till(db)
    till.sell(Line("1001"))
    db.run("IF USER_ID('test_store') IS NULL CREATE USER test_store WITHOUT LOGIN")
    db.run("ALTER ROLE Till ADD MEMBER test_store")
    db.run("EXECUTE AS USER = 'test_store'")
    try:
        assert send(db, till) == (1, 0)
        for forbidden in ("SELECT 1 FROM till.Document", "EXEC rpt.TillsAgainstLedger '20260601', '20260601'"):
            with pytest.raises(pymssql.Error, match="permission was denied"):
                db.rows(forbidden)
    finally:
        db.run("REVERT")


def test_a_day_is_complete_when_every_number_is_here_and_the_shift_is_closed(stores: Company, db: Database) -> None:
    till = open_till(db)
    till.sell(Line("1001"))
    send(db, till)
    assert problems(db, JUNE_1, JUNE_1 + DAY) == {
        ("S001", 1, 1): "the shift has no Z report yet",
        ("S001", 1, 2): "nothing has come since 2026-06-01",
    }
    till.close()
    send(db, till)
    assert list(problems(db, JUNE_1, JUNE_1 + DAY)) == [("S001", 1, 2)]
    # On the second the store was closed. The next number shows that nothing is missing.
    till.at(JUNE_1 + 2 * DAY)
    till.note()
    send(db, till)
    assert problems(db, JUNE_1, JUNE_1 + 2 * DAY) == {}


def test_missing_numbers_hold_up_every_day_that_they_may_belong_to(stores: Company, db: Database) -> None:
    till = open_till(db, last_no_before=100)
    for number in range(5):
        till.at(JUNE_1 + number * DAY)
        till.sell(Line("1001"))
        till.close()
    send(db, till, [101, 102, 103, 104, 107, 108, 110])
    missing = "documents are missing from number {} on"
    # 105 and 106 are from the second, the third or the fourth, as far as anybody can tell.
    assert problems(db, JUNE_1, JUNE_1 + 4 * DAY) == {
        ("S001", 1, 2): missing.format(105),
        ("S001", 1, 3): missing.format(105),
        ("S001", 1, 4): missing.format(105),
        ("S001", 1, 5): missing.format(109),
    }
    send(db, till, [105, 106, 109])
    assert problems(db, JUNE_1, JUNE_1 + 4 * DAY) == {}


def test_the_first_documents_of_a_till_can_be_missing_too(stores: Company, db: Database) -> None:
    till = open_till(db, last_no_before=100)
    till.sell(Line("1001"))
    till.at(JUNE_1 + 2 * DAY)
    till.close()
    send(db, till, [102])
    # Number 101 may be of any day since the till was opened.
    assert problems(db, JUNE_1, JUNE_1 + 2 * DAY) == {
        ("S001", 1, day): "documents are missing from number 101 on" for day in (1, 2, 3)
    }


def test_a_shift_over_midnight_holds_up_both_days_until_its_z_report(stores: Company, db: Database) -> None:
    till = open_till(db)
    till.at(JUNE_1, hour=23)
    till.sell(Line("1001"))
    till.at(JUNE_1 + DAY, hour=0)
    till.sell(Line("1001"))
    send(db, till)
    assert set(problems(db, JUNE_1, JUNE_1 + DAY).values()) == {"the shift has no Z report yet"}
    till.close()
    send(db, till)
    assert problems(db, JUNE_1, JUNE_1 + DAY) == {}


def test_the_first_day_of_a_wrong_shift_over_midnight(stores: Company, db: Database) -> None:
    till = open_till(db)
    till.at(JUNE_1, hour=23)
    till.sell(Line("1001"))
    till.at(JUNE_1 + DAY, hour=1)
    till.shift[False].count += 1
    till.close()
    send(db, till)
    assert problems(db, JUNE_1, JUNE_1) == {("S001", 1, 1): "Z report 2 does not agree with its receipts"}


def test_a_z_report_that_does_not_agree_with_its_receipts_is_noticed(stores: Company, db: Database) -> None:
    till = open_till(db)
    till.sell(Line("1001"))
    till.shift[False].amount += 1
    till.shift[False].paid += 1
    till.close()
    till.at(JUNE_1 + DAY)
    till.take_back(Line("1001"), sold_on=JUNE_1)
    till.shift[True].count += 1
    till.close()
    till.at(JUNE_1 + 2 * DAY)
    till.take_back(Line("1001"), sold_on=JUNE_1)
    till.shift[True].amount += 1
    till.shift[True].paid += 1
    till.close()
    send(db, till)
    assert problems(db, JUNE_1, JUNE_1 + 2 * DAY) == {
        ("S001", 1, day): f"Z report {2 * day} does not agree with its receipts" for day in (1, 2, 3)
    }


def test_nothing_is_expected_from_a_till_before_it_opened_or_after_it_closed(stores: Company, db: Database) -> None:
    open_till(db, desk=1, opened_on=JUNE_1 + DAY)
    open_till(db, desk=2, closed_on=JUNE_1 + DAY)
    assert problems(db, JUNE_1, JUNE_1 + 2 * DAY) == {
        ("S001", 1, 2): "nothing has come yet",
        ("S001", 1, 3): "nothing has come yet",
        ("S001", 2, 1): "nothing has come yet",
        ("S001", 2, 2): "nothing has come yet",
    }


def test_a_receipt_that_was_taken_back_counts_nowhere(stores: Company, db: Database) -> None:
    till = open_till(db)
    till.sell(Line("1001"))
    till.sell(Line("1002"), cash=True)
    till.cancel()
    till.close()
    send(db, till)
    assert problems(db, JUNE_1, JUNE_1) == {}
    assert [row["ItemNo"] for row in db.rows("SELECT ItemNo FROM till.SoldLine")] == ["1001"]


def compare(db: Database, first: dt.date, last: dt.date) -> dict[str, Row]:
    """The report by store. Its causes make the difference, and the list of the causes has the same amounts."""
    report = {row["LocationCode"]: row for row in db.rows("EXEC rpt.TillsAgainstLedger %s, %s", first, last)}
    listed: dict[tuple[str, str], Decimal] = defaultdict(Decimal)
    for row in db.rows("EXEC rpt.TillDifferences %s, %s", first, last):
        assert row["Amount"] != 0
        listed[row["LocationCode"], row["Cause"]] += row["Amount"]
    for store, row in report.items():
        causes = {"no receipt": row["NoReceipt"], "not posted": row["NotPosted"], "other price": row["OtherPrice"]}
        assert row["Difference"] == row["Ledger"] - row["WithoutVat"] == sum(causes.values())
        for cause, amount in causes.items():
            assert amount == listed.pop((store, cause), 0)
    assert not listed
    return report


def test_the_same_goods_for_the_same_money_are_no_difference(stores: Company, db: Database) -> None:
    till = open_till(db)
    # Three receipts with a third of a hryvnia in the VAT, and one posting for all of them.
    for _ in range(3):
        till.sell(Line("1001", 1, 100), cash=True)
    till.sell(Line("1002", 2, 214, 7))
    till.take_back(Line("1002", 1, 107, 7))
    till.close()
    send(db, till)
    stores.post("S001", -3, JUNE_1, sales=250)
    stores.post("S001", -1, JUNE_1, item="1002", sales=100)
    report = compare(db, JUNE_1, JUNE_1)["S001"]
    assert (report["Receipts"], report["Takings"], report["WithoutVat"], report["Difference"], report["Waiting"]) == (
        5,
        407,
        350,
        0,
        0,
    )


def test_each_cause_of_a_difference_is_named(stores: Company, db: Database) -> None:
    till, neighbour = open_till(db), open_till(db, "S002")
    open_till(db, "S002", desk=2)  # never sends anything
    till.sell(Line("1001", 1, 120), Line("1002", 2, 240), Line("1003", 1, 60), cash=True)
    till.close()
    neighbour.sell(Line("1001", 1, 120))
    neighbour.sell(Line("1001", 2, 240), Line("1003", 1, 120))
    neighbour.close()
    send(db, till)
    send(db, neighbour, [2, 3])
    stores.post("S001", -1, JUNE_1, sales=90)  # at another price
    stores.post("S001", -5, JUNE_1, item="1002", sales=500)  # three more than on the receipts
    stores.post("S002", -3, JUNE_1, sales=300)
    report = compare(db, JUNE_1, JUNE_1)
    first, second = report["S001"], report["S002"]
    assert (first["OtherPrice"], first["NoReceipt"], first["NotPosted"], first["Waiting"]) == (-10, 300, -50, 0)
    assert (second["OtherPrice"], second["NoReceipt"], second["NotPosted"], second["Waiting"]) == (0, 100, -100, 1)
    notes = {
        (row["LocationCode"], row["Cause"]): (row["Items"], row["Quantity"], row["Note"])
        for row in db.rows("EXEC rpt.TillDifferences %s, %s", JUNE_1, JUNE_1)
    }
    assert notes == {
        ("S001", "other price"): (1, 0, "1001 Item 1001"),
        ("S001", "no receipt"): (1, 3, "1002 Item 1002"),
        ("S001", "not posted"): (1, -1, "1003 Item 1003"),
        ("S002", "no receipt"): (
            1,
            1,
            "till 1: documents are missing from number 1 on, till 2: nothing has come yet",
        ),
        ("S002", "not posted"): (1, -1, "1003 Item 1003"),
    }
    assert compare(db, JUNE_1 + DAY, JUNE_1 + DAY) == {}


def test_a_report_on_one_store_leaves_the_others_out(stores: Company, db: Database) -> None:
    for store in ("S001", "S002"):
        till = open_till(db, store)
        till.sell(Line("1001"))
        till.close()
        send(db, till)
    for report in ("TillsAgainstLedger", "TillDifferences"):
        rows = db.rows(f"EXEC rpt.{report} %s, %s, 'S002'", JUNE_1, JUNE_1)
        assert [row["LocationCode"] for row in rows] == ["S002"]
        with pytest.raises(pymssql.Error, match="first day is not after its last"):
            db.rows(f"EXEC rpt.{report} %s, %s", JUNE_1 + DAY, JUNE_1)


SALES = st.lists(
    st.tuples(
        st.sampled_from(["S001", "S002"]),
        st.integers(0, 2),  # the day
        st.sampled_from(["1001", "1002", "1003"]),
        st.integers(1, 9),
        st.integers(1, 99_999),  # kopecks for one piece
        st.sampled_from([20, 7, 0]),
        st.sampled_from(["both", "both", "both", "till", "ledger"]),
    ),
    max_size=12,
)


@given(SALES)
@settings(max_examples=40, deadline=None, suppress_health_check=[HealthCheck.function_scoped_fixture])
def test_whatever_happens_the_causes_make_the_difference(
    stores: Company, db: Database, sales: list[tuple[str, int, str, int, int, int, str]]
) -> None:
    for table in (*reversed(TABLES), "till.Register"):
        db.run(f"DELETE FROM {table}")
    stores.forget_movements()
    tills = {store: open_till(db, store) for store in ("S001", "S002")}
    posted: dict[tuple[str, int, str], list[Decimal]] = {}
    for store, day, item, quantity, price, vat, side in sorted(sales, key=lambda sale: sale[1]):
        amount = Decimal(quantity * price) / 100
        if side != "ledger":
            tills[store].at(JUNE_1 + day * DAY)
            tills[store].sell(Line(item, quantity, amount, vat))
        if side != "till":
            net = (amount * 100 / (100 + vat)).quantize(Decimal("0.01"))
            posted.setdefault((store, day, item), []).append(net)
            stores.post(store, -quantity, JUNE_1 + day * DAY, item=item, sales=net)
    for till in tills.values():
        if till.issued:
            send(db, till)
    report = compare(db, JUNE_1, JUNE_1 + 2 * DAY)
    for store in tills:
        ledger = sum((sum(nets) for (place, _, _), nets in posted.items() if place == store), Decimal())
        assert (report[store]["Ledger"] if store in report else 0) == ledger
