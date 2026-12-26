"""A tax invoice as a file for M.E.Doc, and the program that writes those of a month."""

from __future__ import annotations

from decimal import Decimal
from pathlib import Path
from typing import Any

import invoices
import pytest
import tax_invoice
from conftest import COMPANY_DB, Company, Database
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st
from lxml import etree
from made_up_shop import BENEFIT, BOOKS, DAY, JUNE_1, a_day, forget_receipts, make, open_shop, read
from made_up_till import Line, open_till, send


@pytest.fixture
def shop(company: Company, db: Database) -> Company:
    return open_shop(company, db)


def fields(content: bytes) -> dict[str, Any]:
    """The fields of a file. A column of the table is a list."""
    found: dict[str, Any] = {}
    for element in etree.fromstring(content).iter():
        if element.get("ROWNUM"):
            found.setdefault(element.tag, []).append(element.text)
        elif len(element) == 0:
            found[element.tag] = element.text
    return found


def test_the_file_says_what_the_form_asks_for(shop: Company, db: Database) -> None:
    a_day(db, open_till(db), JUNE_1, Line("1001", 2, 240), Line("1002", 1, 107, 7))
    head, lines = read(db, make(db)[0])
    content = tax_invoice.build(head, lines)
    assert content.startswith(b"<?xml version='1.0' encoding='windows-1251'?>")
    file = fields(content)
    today = f"{head['MadeOn']:%d%m%Y}"
    assert {
        name: file[name] for name in ("TIN", "C_DOC", "C_DOC_SUB", "C_DOC_VER", "C_REG", "C_RAJ", "C_STI_ORIG")
    } == {
        "TIN": "12345678",
        "C_DOC": "J12",
        "C_DOC_SUB": "010",
        "C_DOC_VER": "16",
        "C_REG": "26",
        "C_RAJ": "55",
        "C_STI_ORIG": "2655",
    }
    assert (file["PERIOD_MONTH"], file["PERIOD_YEAR"], file["D_FILL"], file["HFILL"]) == (
        "6",
        "2026",
        today,
        "01062026",
    )
    assert (file["HORIG1"], file["HTYPR"], file["HNAMEBUY"], file["HKBUY"]) == ("1", "11", "Неплатник", "100000000000")
    assert (file["HNAMESEL"], file["HKSEL"], file["HNUM"]) == ('ТОВ "ТЕСТ"', "123456789012", "6010")
    assert (file["HBOS"], file["HKBOS"]) == ("Коваль Ірина", "1234567890")
    assert (file["R01G7"], file["R03G7"], file["R01G109"], file["R03G109"]) == ("200.00", "40.00", "100.00", "7.00")
    assert (file["R04G11"], file["R03G11"]) == ("347.00", "47.00")
    assert file["RXXXXG4"] == ["9503", "9025110000"]
    assert file["RXXXXG32"] == ["1"]  # only the second item is imported
    assert (file["RXXXXG4S"], file["RXXXXG105_2S"]) == (["шт", "шт"], ["2009", "2009"])
    assert (file["RXXXXG5"], file["RXXXXG6"], file["RXXXXG008"]) == (["2", "1"], ["100", "100"], ["20", "7"])
    assert (file["RXXXXG010"], file["RXXXXG11_10"]) == (["200.00", "100.00"], ["40", "7"])
    assert not {"R03G10S", "RXXXXG009", "R01G10", "R003G10S"} & file.keys()
    assert tax_invoice.file_name(head) == "26550012345678J1201016100000601010620262655.xml"


def test_the_file_of_goods_without_vat(shop: Company, db: Database) -> None:
    a_day(db, open_till(db), JUNE_1, Line("1001", 1, 120), Line("1003", 3, 100, 0))
    _, free = make(db)
    file = fields(tax_invoice.build(*read(db, free)))
    assert (file["R03G10S"], file["R003G10S"]) == ("Без ПДВ", BOOKS)
    assert (file["R01G10"], file["R04G11"], file["RXXXXG008"], file["RXXXXG009"]) == (
        "100.00",
        "100.00",
        ["903"],
        [str(BENEFIT)],
    )
    assert file["RXXXXG6"] == ["33.333333333333"]
    assert not {"R03G11", "RXXXXG11_10"} & file.keys()


@given(
    st.lists(
        st.tuples(st.sampled_from([("1001", 20), ("1002", 7), ("1003", 0)]), st.integers(1, 9), st.integers(1, 99_999)),
        min_size=1,
        max_size=8,
    )
)
@settings(max_examples=25, deadline=None, suppress_health_check=[HealthCheck.function_scoped_fixture])
def test_the_totals_of_the_file_are_those_of_the_invoice(
    shop: Company, db: Database, sales: list[tuple[tuple[str, int], int, int]]
) -> None:
    forget_receipts(db)
    lines = [Line(item, quantity, Decimal(kopecks) / 100, rate) for (item, rate), quantity, kopecks in sales]
    a_day(db, open_till(db), JUNE_1, *lines)
    for invoice in make(db):
        file = fields(tax_invoice.build(*read(db, invoice)))  # and that it is valid
        assert Decimal(file["R04G11"]) == invoice["BaseAmount"] + invoice["VatAmount"]
        assert Decimal(file.get("R03G11", 0)) == invoice["VatAmount"]
        assert sum(map(Decimal, file["RXXXXG010"])) == invoice["BaseAmount"]


def test_a_file_that_the_schema_refuses_is_not_written(shop: Company, db: Database) -> None:
    a_day(db, open_till(db), JUNE_1, Line("1001"))
    head, lines = read(db, make(db)[0])
    with pytest.raises(tax_invoice.NotValid, match="HKSEL"):
        tax_invoice.build(head | {"VatNo": "not a number"}, lines)


def test_the_program_writes_the_files_of_a_month(
    shop: Company, db: Database, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.setenv("NAVLAB_DATABASE", COMPANY_DB)
    till = open_till(db)
    a_day(db, till, JUNE_1, Line("1001"), Line("1003", 1, 50, 0))
    till.at(JUNE_1 + DAY)
    till.sell(Line("1001"))
    send(db, till)
    assert invoices.main(["2026-06", f"--folder={tmp_path}"]) == 0
    files = {file.name: file.read_bytes() for file in (tmp_path / "2026-06").iterdir()}
    assert sorted(files) == [
        "26550012345678J1201016100000601010620262655.xml",
        "26550012345678J1201016100000601110620262655.xml",
    ]
    printed = capsys.readouterr().out
    assert "2 tax invoices, 2 of them new; 29 days wait." in printed
    assert "2026-06-02  waits: S001 till 1: the shift has no Z report yet" in printed
    assert invoices.main(["2026-06", f"--folder={tmp_path}"]) == 0
    assert {file.name: file.read_bytes() for file in (tmp_path / "2026-06").iterdir()} == files
    assert "2 tax invoices, 0 of them new; 29 days wait." in capsys.readouterr().out


def test_the_program_fails_when_a_receipt_has_come_too_late(
    shop: Company, db: Database, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.setenv("NAVLAB_DATABASE", COMPANY_DB)
    a_day(db, open_till(db), JUNE_1, Line("1001"), Line("1003", 1, 50, 0))
    make(db)
    a_day(db, open_till(db, desk=2), JUNE_1, Line("1001", 1, 60))
    assert invoices.main(["2026-06", f"--folder={tmp_path}"]) == 1
    assert "2026-06-01  receipts over 60.00 came after its invoice was made\n" in capsys.readouterr().err


def test_a_month_is_written_as_one(capsys: pytest.CaptureFixture[str]) -> None:
    with pytest.raises(SystemExit):
        invoices.main(["June"])
    assert "'June' is not a month. Write it as 2026-11." in capsys.readouterr().err
