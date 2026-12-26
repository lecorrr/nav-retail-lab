"""A shop that sells with every rate of VAT, and the tax invoices of its days."""

from __future__ import annotations

import datetime as dt

from conftest import Company, Database, Row
from made_up_till import Line, Till, send

JUNE_1 = dt.date(2026, 6, 1)
DAY = dt.timedelta(days=1)
BENEFIT = 14_060_425
BOOKS = "підпункт 197.1.25 Податкового кодексу України"


def open_shop(company: Company, db: Database) -> Company:
    """A store that sells toys, something with the reduced rate, and books, which are free of VAT."""
    company.location("S001")
    company.location("S002")
    company.item("1002", vat_group="VAT7", tariff="9025110000", origin="DE")
    company.item("1003", vat_group="BOOKS", tariff="4901")
    company.insert(
        "Company Information",
        {"Name": 'ТОВ "ТЕСТ"', "Registration No_": "12345678", "VAT Registration No_": "123456789012"},
    )
    db.run("INSERT INTO vat.Signer (TaxOfficeCode, Name, PersonalTaxNo) VALUES (2655, N'Коваль Ірина', '1234567890')")
    db.run(
        "INSERT INTO vat.Exemption (VatProdPostingGroup, BenefitCode, LegalBasis) VALUES ('BOOKS', %d, %s)",
        BENEFIT,
        BOOKS,
    )
    enter_pieces(db)
    return company


def enter_pieces(db: Database) -> None:
    """The unit of every made-up item. It stays when a test is over, like the units that a migration has entered."""
    db.run(
        "INSERT INTO vat.Unit (UnitOfMeasureCode, Name, ClassifierCode) SELECT 'PCS', N'шт', '2009'"
        " WHERE NOT EXISTS (SELECT 1 FROM vat.Unit WHERE UnitOfMeasureCode = 'PCS')"
    )


def forget_receipts(db: Database) -> None:
    """And the tax invoices that were made from them."""
    for table in ("InvoiceLine", "Invoice"):
        db.run(f"DELETE FROM vat.{table}")
    for table in ("ZReport", "ReceiptLine", "Receipt", "Document", "Register"):
        db.run(f"DELETE FROM till.{table}")


def a_day(db: Database, till: Till, day: dt.date, *lines: Line) -> None:
    till.at(day)
    till.sell(*lines)
    till.close()
    send(db, till)


def make(db: Database, first: dt.date = JUNE_1, last: dt.date = JUNE_1) -> list[Row]:
    return db.rows("EXEC vat.MakeInvoices %s, %s", first, last)


def read(db: Database, invoice: Row) -> tuple[Row, list[Row]]:
    with db.connection.cursor(as_dict=True) as cursor:
        cursor.execute("EXEC vat.ReadInvoice %d", (invoice["InvoiceId"],))
        [head] = cursor.fetchall()
        cursor.nextset()
        return head, list(cursor.fetchall())
