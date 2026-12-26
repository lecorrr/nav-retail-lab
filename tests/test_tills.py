"""What the tills send, and that each document is stored once."""

from __future__ import annotations

import datetime as dt
from decimal import Decimal
from typing import Any

import pymssql
import pytest
from conftest import Company, Database, at_once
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
        with pytest.raises(pymssql.Error, match="permission was denied"):
            db.rows("SELECT 1 FROM till.Document")
    finally:
        db.run("REVERT")
