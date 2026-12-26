"""The simulated tills: documents as the tax service defines them, the sales of the ledger, and what goes wrong."""

from __future__ import annotations

import datetime as dt
from typing import NamedTuple

import pymssql
import pytest
from conftest import Database, Row
from lxml import etree
from tax_invoice import SCHEMAS

FIRST, LAST = dt.date(2026, 11, 1), dt.date(2026, 11, 30)
NOW_IN_DECEMBER = dt.date(2026, 12, 31)


class Month(NamedTuple):
    """What the reports said when the tills had sent their files, and when the late ones had come too."""

    db: Database
    sent: Row
    differences: list[Row]
    waiting: list[Row]
    sent_again: Row
    differences_later: list[Row]
    waiting_later: list[Row]


@pytest.fixture(scope="module")
def november(tiny: Database) -> Month:
    tiny.run("EXEC sim.CreateReceipts %s, %s", FIRST, LAST)
    [sent] = tiny.rows("EXEC sim.SendReceipts %s, %s", FIRST, LAST)
    first = look(tiny)
    [again] = tiny.rows("EXEC sim.SendReceipts %s, %s, 1", FIRST, LAST)
    return Month(tiny, sent, *first, again, *look(tiny))


def look(db: Database) -> tuple[list[Row], list[Row]]:
    differences = db.rows("EXEC rpt.TillDifferences %s, %s", FIRST, LAST)
    return differences, db.rows("SELECT * FROM till.DayOfRegister(%s, %s) WHERE Problem IS NOT NULL", FIRST, LAST)


def test_the_documents_are_what_the_tax_service_wants(november: Month) -> None:
    schemas = {
        tag: etree.XMLSchema(etree.parse(SCHEMAS / file))
        for tag, file in {"CHECK": "check01.xsd", "ZREP": "zrep01.xsd"}.items()
    }
    documents = [
        document
        for package in november.db.rows("SELECT Content FROM sim.TillPackage")
        for document in etree.fromstring(package["Content"])
    ]
    assert len(documents) == november.sent["NewDocuments"] + november.sent_again["NewDocuments"]
    for document in documents:
        schemas[document.tag].assertValid(document)
    kinds = {
        (document.findtext("CHECKHEAD/DOCTYPE"), document.findtext("CHECKHEAD/DOCSUBTYPE")) for document in documents
    }
    # Z reports, shifts opened and closed, sales, returns, and receipts that were taken back.
    assert kinds == {(None, None), ("100", None), ("101", None), ("0", "0"), ("0", "1"), ("0", "5")}


def test_the_receipts_are_the_sales_of_the_ledger_but_for_what_goes_wrong(november: Month) -> None:
    first = [(row["Day"].day, row["LocationCode"], row["Cause"]) for row in november.differences]
    assert first == [
        (6, "S001", "not posted"),
        (12, "S003", "no receipt"),
        (16, "S002", "other price"),
        (18, "S002", "no receipt"),
    ]
    later = [(row["Day"].day, row["LocationCode"], row["Cause"]) for row in november.differences_later]
    assert later == [(6, "S001", "not posted"), (16, "S002", "other price")]


def test_the_days_with_missing_documents_wait_until_these_have_come(november: Month) -> None:
    assert (november.sent["FilesStillInTheStores"], november.sent_again["FilesStillInTheStores"]) == (2, 0)
    assert [(row["LocationCode"], row["Day"].day) for row in november.waiting] == [
        ("S002", 18),
        ("S003", 11),
        ("S003", 12),
        ("S003", 13),
    ]
    assert november.waiting_later == []
    assert november.sent["DocumentsSentAgain"] > 0  # some answers got lost
    # The rest was sent once more, and nothing of it was stored twice.
    assert november.sent_again["DocumentsSentAgain"] >= november.sent["NewDocuments"]


def test_nobody_pays_kopecks_in_cash(november: Month) -> None:
    assert november.db.value("SELECT COUNT(*) FROM till.Receipt WHERE CashAmount % 0.5 <> 0") == 0
    assert november.db.value("SELECT COUNT(*) FROM till.Receipt WHERE Rounding <> 0") > 0


def test_the_tills_go_on_where_they_were(november: Month) -> None:
    db = november.db
    files = db.value("SELECT COUNT(*) FROM sim.TillPackage")
    db.run("EXEC sim.CreateReceipts %s, %s", FIRST, LAST)
    assert db.value("SELECT COUNT(*) FROM sim.TillPackage") == files
    with pytest.raises(pymssql.Error, match="Give a period after the last one"):
        db.run("EXEC sim.CreateReceipts %s, %s", dt.date(2026, 10, 1), dt.date(2026, 10, 31))
    # December is not over in this company. It ends on the 20th.
    db.run("EXEC sim.CreateReceipts %s, %s", LAST + dt.timedelta(days=1), NOW_IN_DECEMBER)
    db.run("EXEC sim.SendReceipts %s, %s, 1", LAST + dt.timedelta(days=1), NOW_IN_DECEMBER)
    assert str(db.value("SELECT MAX(Day) FROM sim.TillPackage")) == "2026-12-20"
    assert db.rows("SELECT * FROM till.MissingNumbers") == []


def test_receipts_need_a_company_and_a_period_of_its_trade(db: Database) -> None:
    with pytest.raises(pymssql.Error, match="Load a company, and give a period of its trade"):
        db.run("EXEC sim.CreateReceipts %s, %s", FIRST, LAST)
