"""What BAS has to know about the stores: what is in each document, and when one is written anew."""

from __future__ import annotations

from decimal import Decimal
from typing import Any

import pytest
from conftest import Company, Database
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st
from lxml import etree
from made_up_books import Books
from made_up_shop import DAY, JUNE_1
from made_up_till import Line
from message import KEYS, parse


@pytest.fixture
def books(company: Company, db: Database) -> Books:
    return Books(company, db)


def written(books: Books) -> dict[tuple[str, str], Any]:
    """Every document after a look at what has changed. All of them together have to make a message."""
    books.db.run("EXEC bas.RegisterChanges")
    found = {name: row["Content"] for name, row in books.documents().items()}
    in_order = "".join(found[name] for name in sorted(found, key=lambda name: list(KEYS).index(name[0])))
    parse(f'<Message From="NAV" To="BAS" No="1" TakenNo="0" ConfirmedNo="0">{in_order}</Message>', sender="NAV")
    return {name: etree.fromstring(content) for name, content in found.items()}


def test_bas_has_to_know_stores_vendors_goods_and_sales(books: Books) -> None:
    books.company.insert("Location", {"Code": "TRANSIT", "Name": "On the road", "Use As In-Transit": 1})
    books.next_day(120, 240)
    number = books.receive_goods(cost=55)
    documents = written(books)
    assert set(documents) == {
        ("Store", "CENTRAL"),
        ("Store", "S001"),
        ("Store", "S002"),
        ("Vendor", "V1"),
        ("GoodsReceived", number),
        ("RetailSales", "S001 2026-06-01"),
        ("RetailSales", "S002 2026-06-01"),
    }
    assert documents["Vendor", "V1"].get("Name") == "Vendor & Co"
    received = documents["GoodsReceived", number]
    assert dict(received.attrib) == {"No": number, "Date": "2026-06-01", "Vendor": "V1", "VendorDocument": "A-17"}
    assert dict(received[0].attrib) == {"Store": "CENTRAL", "Category": "TOYS", "Quantity": "5.000", "Amount": "55.00"}


def test_the_sales_of_a_store_and_a_day(books: Books) -> None:
    books.next_day(120, 120)
    books.day += DAY
    till = books.tills["S001"]
    till.at(books.day)
    till.sell(Line("1001", 2, Decimal("99.80")), Line("1002", 1, 107, 7), cash=True)
    till.sell(Line("1001", 1, 60))
    till.take_back(Line("1002", 1, 107, 7), cash=True)
    till.take_back(Line("1001", 1, 120), sold_on=JUNE_1)
    books.end_day()
    books.company.post("S001", -1, books.day, cost=-30)
    books.company.post("S001", -1, books.day, cost=-7, item="1002")
    day = written(books)["RetailSales", "S001 2026-06-02"]
    # 206.80 becomes 207.00 in cash, and 107.00 went back.
    assert dict(day.attrib) == {
        "Store": "S001",
        "Date": "2026-06-02",
        "Cash": "100.00",
        "Card": "-60.00",
        "Rounding": "0.20",
    }
    assert [(part.tag, *part.attrib.values()) for part in day] == [
        ("Vat", "7", "0.00", "0.00"),
        ("Vat", "20", "159.80", "26.63"),
        ("Goods", "FOOD", "0.00", "7.00"),
        ("Goods", "TOYS", "159.80", "30.00"),
        ("Returned", "2026-06-01", "20", "120.00"),
    ]


def test_a_store_that_only_the_tills_or_only_the_ledger_knows_on_a_day(books: Books) -> None:
    books.day = JUNE_1
    books.tills["S001"].at(JUNE_1)
    books.tills["S001"].sell(Line("1001", 1, 120))  # Navision has not taken it
    books.end_day()
    books.company.post("S002", -1, JUNE_1, cost=-10)  # and here nobody has rung it up
    documents = written(books)
    assert [
        [tuple(part.attrib.values()) for part in documents["RetailSales", f"{store} 2026-06-01"].iter("Goods")]
        for store in books.tills
    ] == [[("TOYS", "120.00", "0.00")], [("TOYS", "0.00", "10.00")]]


@given(st.lists(st.tuples(st.integers(1, 99_999), st.integers(1, 99_999)), min_size=1, max_size=4))
@settings(max_examples=20, deadline=None, suppress_health_check=[HealthCheck.function_scoped_fixture])
def test_the_vat_of_the_stores_is_that_of_the_invoice(books: Books, days: list[tuple[int, int]]) -> None:
    books.reset()
    for amounts in days:
        books.day += DAY
        for till, kopecks in zip(books.tills.values(), amounts, strict=True):
            till.at(books.day)
            till.sell(Line("1001", 1, Decimal(kopecks) / 100), cash=True)
        books.end_day()
    documents = written(books)
    for invoice in books.db.rows("SELECT * FROM vat.InvoiceTotals(%s, %s)", JUNE_1, books.day):
        sales = [documents["RetailSales", f"{store} {invoice['Day']}"] for store in books.tills]
        assert sum(Decimal(day.find("Vat").get("Vat")) for day in sales) == invoice["VatAmount"]
        assert sum(Decimal(day.find("Vat").get("Amount")) for day in sales) == invoice["Takings"]
        for day in sales:
            paid = Decimal(day.get("Cash")) + Decimal(day.get("Card"))
            assert paid == Decimal(day.find("Vat").get("Amount")) + Decimal(day.get("Rounding"))


def test_only_what_reads_differently_has_to_be_sent_again(books: Books) -> None:
    books.next_day(120, 240)
    books.next_day(120, 240)
    books.receive_goods(cost=55)
    written(books)
    books.db.run("UPDATE bas.Document SET FirstSentIn = 1, IsConfirmed = 1")
    books.adjust_cost(books.sales[0], -2)
    books.adjust_cost(books.receipts[0], 5)
    books.db.run("UPDATE nav.[Vendor] SET [Name] = 'VENDOR & CO'")
    documents = written(books)
    assert {name for name, row in books.documents().items() if row["State"] == "not sent yet"} == {
        ("RetailSales", "S001 2026-06-01"),
        ("GoodsReceived", "PR1"),
        ("Vendor", "V1"),
    }
    assert documents["RetailSales", "S001 2026-06-01"].find("Goods").get("Cost") == "12.00"
    assert documents["GoodsReceived", "PR1"][0].get("Amount") == "60.00"


def test_what_belongs_to_the_time_before_is_left_out(books: Books) -> None:
    books.day = JUNE_1
    books.receive_goods(cost=55)
    books.day = JUNE_1 - DAY
    books.next_day(120)
    books.next_day(120)
    books.db.run("UPDATE bas.Exchange SET BeginsOn = %s", JUNE_1 + DAY)
    assert {name for name in written(books) if name[0] in ("RetailSales", "GoodsReceived")} == {
        ("RetailSales", "S001 2026-06-02")
    }


def test_a_day_without_its_tax_invoice_is_not_told_yet(books: Books) -> None:
    books.next_day(120)
    books.tills["S001"].at(books.day + DAY)
    books.tills["S001"].sell(Line("1001"))
    books.company.post("S001", -1, books.day + DAY)
    assert [key for kind, key in written(books) if kind == "RetailSales"] == ["S001 2026-06-01"]
