"""The daily tax invoices: which days get one, and what is in it."""

from __future__ import annotations

import datetime as dt
from collections import defaultdict
from decimal import ROUND_HALF_UP, Decimal

import pymssql
import pytest
from conftest import Company, Database, at_once
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st
from made_up_shop import BENEFIT, BOOKS, DAY, JUNE_1, a_day, forget_receipts, make, open_shop, read
from made_up_till import Line, open_till, send

KOPECK = Decimal("0.01")


@pytest.fixture
def shop(company: Company, db: Database) -> Company:
    return open_shop(company, db)


def test_a_day_becomes_one_invoice_for_all_stores(shop: Company, db: Database) -> None:
    a_day(db, open_till(db), JUNE_1, Line("1001", 2, 240), Line("1002", 1, 107, 7))
    a_day(db, open_till(db, "S002"), JUNE_1, Line("1001", 1, 100))
    [invoice] = make(db)
    assert (invoice["State"], invoice["IsExempt"], invoice["Takings"]) == ("made", False, 447)
    assert (invoice["BaseAmount"], invoice["VatAmount"]) == (Decimal("383.33"), Decimal("63.67"))
    _, lines = read(db, invoice)
    # Two prices of one item are two lines.
    assert [
        (
            line["Description"],
            line["Quantity"],
            line["UnitPrice"],
            line["RateCode"],
            line["BaseAmount"],
            line["VatAmount"],
        )
        for line in lines
    ] == [
        ("Item 1001", 1, Decimal("83.33"), 20, Decimal("83.33"), Decimal("16.666")),
        ("Item 1001", 2, 100, 20, 200, 40),
        ("Item 1002", 1, 100, 7, 100, 7),
    ]


def test_goods_without_vat_get_an_invoice_of_their_own(shop: Company, db: Database) -> None:
    a_day(db, open_till(db), JUNE_1, Line("1001", 1, 120), Line("1003", 3, 100, 0))
    taxed, free = make(db)
    assert [(invoice["InvoiceNo"], invoice["IsExempt"], invoice["VatAmount"]) for invoice in (taxed, free)] == [
        (6010, False, 20),
        (6011, True, 0),
    ]
    head, [line] = read(db, free)
    assert (head["LegalBasis"], line["RateCode"], line["BenefitCode"]) == (BOOKS, 903, BENEFIT)
    assert (line["Quantity"], line["UnitPrice"], line["BaseAmount"]) == (3, Decimal("33.333333333333"), 100)


def test_an_invoice_is_made_once(shop: Company, db: Database) -> None:
    till = open_till(db)
    a_day(db, till, JUNE_1 + DAY, Line("1001"))
    [_, invoice] = make(db, JUNE_1, JUNE_1 + DAY)
    before = read(db, invoice)
    a_day(db, till, JUNE_1 + 2 * DAY, Line("1001", 1, 60))
    nothing, again, new = make(db, JUNE_1, JUNE_1 + 2 * DAY)
    assert [day["State"] for day in (nothing, again, new)] == ["nothing sold", "made before", "made"]
    assert again["InvoiceId"] == invoice["InvoiceId"] != new["InvoiceId"]
    assert read(db, again) == before


def test_a_restored_database_makes_the_same_invoice_again(shop: Company, db: Database) -> None:
    a_day(db, open_till(db), JUNE_1, Line("1001"), Line("1003", 3, 100, 0))
    before = [read(db, invoice) for invoice in make(db)]
    db.run("DELETE FROM vat.InvoiceLine")
    db.run("DELETE FROM vat.Invoice")
    again = [read(db, invoice) for invoice in make(db)]
    # Only the day on which it was made may differ.
    assert [(head | {"MadeOn": None}, lines) for head, lines in again] == [
        (head | {"MadeOn": None}, lines) for head, lines in before
    ]


def test_a_receipt_that_comes_after_the_invoice_is_noticed(shop: Company, db: Database) -> None:
    for till in (open_till(db), open_till(db, "S002")):
        a_day(db, till, JUNE_1, Line("1001"), Line("1003", 1, 50, 0))
        a_day(db, till, JUNE_1 + DAY, Line("1001"))
    before = make(db, JUNE_1, JUNE_1 + DAY)
    # Nobody had entered this till, so nobody waited for it.
    a_day(db, open_till(db, "S002", desk=2), JUNE_1, Line("1001", 1, 60))
    after = make(db, JUNE_1, JUNE_1 + DAY)
    assert [(day["State"], day["ComeSince"]) for day in after] == [("receipts changed", 60)] * 2 + [("made before", 0)]
    assert [day["Takings"] for day in after] == [day["Takings"] for day in before] == [240, 100, 240]


def test_the_number_follows_from_the_day(shop: Company, db: Database) -> None:
    till, days = open_till(db), (dt.date(2026, 12, 9), dt.date(2026, 12, 31), dt.date(2027, 1, 1))
    for day in days:
        a_day(db, till, day, Line("1001"), Line("1003", 1, 50, 0))
    made = [day for day in make(db, days[0], days[-1]) if day["State"] == "made"]
    assert [invoice["InvoiceNo"] for invoice in made] == [12090, 12091, 12310, 12311, 1010, 1011]


def test_a_day_waits_for_all_its_documents(shop: Company, db: Database) -> None:
    till, neighbour = open_till(db), open_till(db, "S002")
    a_day(db, till, JUNE_1, Line("1001"))
    neighbour.sell(Line("1001"))
    neighbour.sell(Line("1001"))
    neighbour.close()
    send(db, neighbour, [1, 3])
    [day] = make(db)
    assert (day["State"], day["InvoiceNo"]) == ("waits", None)
    assert day["WaitsFor"] == "S002 till 1: documents are missing from number 2 on"
    send(db, neighbour)
    [day] = make(db)
    assert (day["State"], day["Takings"]) == ("made", 360)


@pytest.mark.parametrize(
    ("tariff", "origin", "vat", "reason"),
    [
        ("", "UA", 20, "it has no tariff code"),
        ("95030", "UA", 20, "it has no tariff code"),
        ("95O3", "UA", 20, "it has no tariff code"),  # with a letter
        ("9503001000", "", 20, "it has no country of origin"),
        ("9503", "CN", 20, "it is imported, so its tariff code needs all ten digits"),
        ("9503", "UA", 0, "it was sold without VAT, and vat.Exemption does not say why"),
    ],
)
def test_a_day_waits_until_its_goods_can_be_described(  # noqa: PLR0913, PLR0917 - one for each part of the case
    shop: Company, db: Database, tariff: str, origin: str, vat: int, reason: str
) -> None:
    shop.item("1004", tariff=tariff, origin=origin)
    a_day(db, open_till(db), JUNE_1, Line("1001"), Line("1004", 1, 100, vat))
    [day] = make(db)
    assert (day["State"], day["WaitsFor"]) == ("waits", f"item 1004: {reason}")
    db.run(
        "UPDATE nav.[Item] SET [Tariff No_] = '9503001000', [Country_Region of Origin Code] = 'CN',"
        " [VAT Prod_ Posting Group] = 'BOOKS' WHERE [No_] = '1004'"
    )
    assert {day["State"] for day in make(db)} == {"made"}


def test_a_day_waits_for_an_item_or_a_unit_that_nobody_knows(shop: Company, db: Database) -> None:
    till = open_till(db)
    a_day(db, till, JUNE_1, Line("9999"))
    a_day(db, till, JUNE_1 + DAY, Line("1001"))
    db.run("UPDATE nav.[Item] SET [Base Unit of Measure] = 'BOX' WHERE [No_] = '1001'")
    first, second = make(db, JUNE_1, JUNE_1 + DAY)
    assert first["WaitsFor"] == "item 9999: it is not in Navision"
    assert second["WaitsFor"] == "item 1001: its unit BOX is not in vat.Unit"


def test_what_came_back_on_the_same_day_is_taken_off(shop: Company, db: Database) -> None:
    till = open_till(db)
    till.sell(Line("1001", 3, 100), Line("1002", 1, 107, 7), cash=True)
    # One of three for 100.00 cannot be had for a third.
    till.take_back(Line("1001", 1, Decimal("33.33")))
    till.take_back(Line("1002", 1, 107, 7))
    till.close()
    # Sold yesterday: that belongs to an adjustment of yesterday's invoice.
    till.at(JUNE_1 + DAY)
    till.take_back(Line("1001", 1, Decimal("33.33")), sold_on=JUNE_1)
    till.close()
    send(db, till)
    first, second = make(db, JUNE_1, JUNE_1 + DAY)
    assert (first["Takings"], first["Lines"], second["State"]) == (Decimal("66.67"), 1, "nothing sold")
    assert first["VatOnZReports"] == first["VatAmount"] == Decimal("11.11")
    [line] = read(db, first)[1]
    assert (line["Quantity"], line["BaseAmount"], line["UnitPrice"]) == (2, Decimal("55.56"), Decimal("27.78"))


def test_what_came_back_does_not_look_like_a_late_receipt(shop: Company, db: Database) -> None:
    till = open_till(db)
    till.sell(Line("1001", 3, 100), Line("1002", 1, 107, 7))
    for _ in range(3):
        till.take_back(Line("1001", 1, Decimal("33.33")))  # a kopeck stays, and no piece to go with it
    till.close()
    till.at(JUNE_1 + DAY)
    till.sell(Line("1002", 1, 107, 7))
    till.take_back(Line("1002", 1, 107, 7), sold_on=JUNE_1)
    till.close()
    send(db, till)
    make(db, JUNE_1, JUNE_1 + DAY)
    again = make(db, JUNE_1, JUNE_1 + DAY)
    assert [(day["State"], day["Takings"]) for day in again] == [("made before", 107), ("made before", 107)]


def test_the_rate_on_the_receipt_counts(shop: Company, db: Database) -> None:
    a_day(db, open_till(db), JUNE_1, Line("1003", 1, 120, 20))
    [invoice] = make(db)
    [line] = read(db, invoice)[1]
    assert (invoice["IsExempt"], line["RateCode"], line["BenefitCode"]) == (False, 20, None)


def test_more_than_was_sold_cannot_come_back(shop: Company, db: Database) -> None:
    till = open_till(db)
    till.sell(Line("1001"))
    till.take_back(Line("1001", 2, 240))
    till.close()
    send(db, till)
    assert make(db)[0]["WaitsFor"] == "item 1001: more came back than was sold"


def test_two_accountants_at_once_make_one_set_of_invoices(shop: Company, db: Database) -> None:
    till = open_till(db)
    for number in range(5):
        a_day(db, till, JUNE_1 + number * DAY, Line("1001"))
    work = [lambda connection: connection.run("EXEC vat.MakeInvoices %s, %s", JUNE_1, JUNE_1 + 4 * DAY)] * 4
    assert at_once(work) == []
    assert db.rows("SELECT Day, IsExempt FROM vat.Invoice ORDER BY Day") == [
        {"Day": JUNE_1 + number * DAY, "IsExempt": False} for number in range(5)
    ]


@pytest.mark.parametrize(
    ("day", "last_day"),
    [
        ("2026-06-01", "2026-07-05"),
        ("2026-06-15", "2026-07-05"),
        ("2026-06-16", "2026-07-18"),
        ("2026-12-31", "2027-01-18"),
    ],
)
def test_the_last_day_to_register_an_invoice(db: Database, day: str, last_day: str) -> None:
    assert str(db.value("SELECT LastDay FROM vat.RegisterBy(%s)", day)) == last_day


def test_a_period_has_to_make_sense(db: Database) -> None:
    for first, last in ((JUNE_1, JUNE_1 - DAY), (JUNE_1, JUNE_1 + 367 * DAY)):
        with pytest.raises(pymssql.Error, match="Give a period of a year at most"):
            make(db, first, last)


def test_an_invoice_needs_the_company_and_somebody_who_signs(shop: Company, db: Database) -> None:
    a_day(db, open_till(db), JUNE_1, Line("1001"))
    [invoice] = make(db)
    with pytest.raises(pymssql.Error, match="There is no such tax invoice"):
        db.rows("EXEC vat.ReadInvoice -1")
    db.run("DELETE FROM vat.Signer")
    with pytest.raises(pymssql.Error, match=r"Fill in the Company Information in Navision, and vat\.Signer"):
        read(db, invoice)


def total_with_vat(base: Decimal, rate: int) -> Decimal:
    return base + (base * rate / 100).quantize(KOPECK, ROUND_HALF_UP)


SALES = st.lists(
    st.tuples(st.sampled_from(["1001", "1002", "1003"]), st.integers(1, 9), st.integers(1, 300_000), st.booleans()),
    min_size=1,
    max_size=12,
)


@given(SALES)
@settings(max_examples=40, deadline=None, suppress_health_check=[HealthCheck.function_scoped_fixture])
def test_an_invoice_is_the_takings_of_the_day_to_the_kopeck(
    shop: Company, db: Database, sales: list[tuple[str, int, int, bool]]
) -> None:
    forget_receipts(db)
    rates = {"1001": 20, "1002": 7, "1003": 0}
    till = open_till(db)
    takings: dict[int, Decimal] = defaultdict(Decimal)
    for item, quantity, kopecks, cash in sales:
        amount = Decimal(kopecks) / 100
        takings[rates[item]] += amount
        till.sell(Line(item, quantity, amount, rates[item]), cash=cash)
    till.close()
    send(db, till)
    made = make(db)
    lines = [line for invoice in made for line in read(db, invoice)[1]]
    for rate, amount in takings.items():
        of_rate = [line for line in lines if line["RateCode"] == (rate or 903)]
        base = sum((line["BaseAmount"] for line in of_rate), Decimal())
        assert base == (amount * 100 / (100 + rate)).quantize(KOPECK, ROUND_HALF_UP)
        # A kopeck is off only when no base gives this sum.
        possible = any(total_with_vat(base + step * KOPECK, rate) == amount for step in (-2, -1, 0, 1, 2))
        assert (total_with_vat(base, rate) == amount) == possible
        assert abs(total_with_vat(base, rate) - amount) <= KOPECK
    for line in lines:
        assert (line["Quantity"] * line["UnitPrice"]).quantize(KOPECK, ROUND_HALF_UP) == line["BaseAmount"]
    for invoice in made:
        assert invoice["Difference"] == invoice["BaseAmount"] + invoice["VatAmount"] - invoice["Takings"]
