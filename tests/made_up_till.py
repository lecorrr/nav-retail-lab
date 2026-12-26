"""A till that issues whatever a test wants, as documents of the tax service."""

from __future__ import annotations

import datetime as dt
import hashlib
import uuid
from dataclasses import dataclass, field
from decimal import ROUND_HALF_UP, Decimal
from typing import NamedTuple

from conftest import Database
from lxml import etree

KOPECK = Decimal("0.01")
LETTERS = {20: "А", 7: "Б"}  # goods without VAT have none


class Line(NamedTuple):
    item: str
    quantity: Decimal | int = 1
    amount: Decimal | int = 120  # with VAT and less the discount
    vat: int = 20
    discount: Decimal | int = 0


def kopecks(amount: Decimal | int) -> Decimal:
    return Decimal(amount).quantize(KOPECK, ROUND_HALF_UP)


def rounded_for_cash(amount: Decimal) -> Decimal:
    """There is nothing smaller than 50 kopecks."""
    return kopecks((amount * 2).quantize(Decimal(1), ROUND_HALF_UP) / 2)


@dataclass
class Shift:
    """What a Z report adds up."""

    count: int = 0
    amount: Decimal = Decimal()
    paid: Decimal = Decimal()
    vat: Decimal = Decimal()


@dataclass
class Till:
    register_no: int
    number: int = 0  # of the last document
    clock: dt.datetime = field(default_factory=lambda: dt.datetime(2026, 6, 1, 9))
    issued: dict[int, bytes] = field(default_factory=dict)
    shift: dict[bool, Shift] = field(default_factory=lambda: {False: Shift(), True: Shift()})
    last: tuple[bool, Shift] | None = None

    def at(self, day: dt.date, hour: int = 9) -> None:
        self.clock = dt.datetime.combine(day, dt.time(hour))

    def sell(self, *lines: Line, cash: bool = False) -> int:
        return self.receipt(lines, cash=cash)

    def take_back(self, *lines: Line, sold_on: dt.date | None = None, cash: bool = False) -> int:
        return self.receipt(lines, cash=cash, sold_on=sold_on or self.clock.date())

    def receipt(self, lines: tuple[Line, ...], *, cash: bool, sold_on: dt.date | None = None) -> int:
        is_return = sold_on is not None
        amount = sum((kopecks(line.amount) for line in lines), Decimal())
        paid = rounded_for_cash(amount) if cash else amount
        check = etree.Element("CHECK")
        head = self.head(check, "CHECKHEAD", doctype=0, subtype=int(is_return), sold_on=sold_on)
        total = etree.SubElement(check, "CHECKTOTAL")
        add(total, SUM=paid)
        if paid != amount:
            add(total, RNDSUM=amount - paid, NORNDSUM=amount)
        add(row(check, "CHECKPAY", 1), PAYFORMCD=int(not cash), PAYFORMNM="ГОТІВКА" if cash else "КАРТКА", SUM=paid)
        vat = Decimal()
        for number, rate in enumerate(sorted({line.vat for line in lines} & LETTERS.keys()), 1):
            of_rate = sum((kopecks(line.amount) for line in lines if line.vat == rate), Decimal())
            tax = kopecks(of_rate * rate / (100 + rate))
            vat += tax
            names = {"TYPE": 0, "NAME": "ПДВ", "LETTER": LETTERS[rate], "PRC": kopecks(rate)}
            add(row(check, "CHECKTAX", number), **names, TURNOVER=of_rate, SUM=tax)
        for number, line in enumerate(lines, 1):
            full = kopecks(line.amount) + kopecks(line.discount)
            entry = row(check, "CHECKBODY", number)
            add(
                entry,
                CODE=line.item,
                NAME=f"Item {line.item}",
                AMOUNT=line.quantity,
                **({"LETTERS": LETTERS[line.vat]} if line.vat else {}),
                COST=full,
            )
            if line.discount:
                add(entry, DISCOUNTSUM=kopecks(line.discount))
        self.last = is_return, Shift(1, amount, paid, vat)
        self.count(1)
        return self.issue(check, head)

    def count(self, sign: int) -> None:
        assert self.last
        is_return, one = self.last
        shift = self.shift[is_return]
        shift.count += sign
        shift.amount += sign * one.amount
        shift.paid += sign * one.paid
        shift.vat += sign * one.vat

    def cancel(self) -> int:
        """Takes back the receipt before."""
        self.count(-1)
        check = etree.Element("CHECK")
        return self.issue(check, self.head(check, "CHECKHEAD", doctype=0, subtype=5))

    def note(self) -> int:
        check = etree.Element("CHECK")
        return self.issue(check, self.head(check, "CHECKHEAD", doctype=100))

    def close(self) -> int:
        """The Z report of the shift."""
        report = etree.Element("ZREP")
        head = self.head(report, "ZREPHEAD")
        for is_return, name in ((False, "ZREPREALIZ"), (True, "ZREPRETURN")):
            shift = self.shift[is_return]
            if not shift.count:
                continue
            part = etree.SubElement(report, name)
            add(part, SUM=shift.paid)
            if shift.paid != shift.amount:
                add(part, RNDSUM=shift.amount - shift.paid, NORNDSUM=shift.amount)
            add(part, ORDERSCNT=shift.count)
            names = {"TYPE": 0, "NAME": "ПДВ", "PRC": kopecks(20)}
            add(row(part, "TAXES", 1), **names, TURNOVER=shift.amount, SUM=shift.vat)
        self.shift = {False: Shift(), True: Shift()}
        return self.issue(report, head)

    def head(
        self,
        document: etree._Element,
        name: str,
        *,
        doctype: int | None = None,
        subtype: int | None = None,
        sold_on: dt.date | None = None,
    ) -> etree._Element:
        self.number += 1
        self.clock += dt.timedelta(minutes=1)
        head = etree.SubElement(document, name)
        if doctype is not None:
            add(head, DOCTYPE=doctype)
        if subtype is not None:
            add(head, DOCSUBTYPE=subtype)
        identity = uuid.UUID(bytes=hashlib.md5(f"{self.register_no}-{self.number}".encode()).digest())  # noqa: S324
        add(head, UID=str(identity).upper(), TIN="12345678", ORGNM='ТОВ "ТЕСТ"', POINTNM="Магазин")
        add(head, ORDERDATE=f"{self.clock:%d%m%Y}", ORDERTIME=f"{self.clock:%H%M%S}", ORDERNUM=self.number)
        add(head, CASHDESKNUM=1, CASHREGISTERNUM=self.register_no)
        if sold_on:
            add(head, ORDERRETDATE=f"{sold_on:%d%m%Y}")
        add(head, VER=1)
        return head

    def issue(self, document: etree._Element, head: etree._Element) -> int:
        self.issued[self.number] = etree.tostring(document, encoding="unicode").encode("cp1251")
        return self.number


def add(parent: etree._Element, **fields: object) -> None:
    for name, value in fields.items():
        etree.SubElement(parent, name).text = str(value)


def row(parent: etree._Element, name: str, number: int) -> etree._Element:
    """A numbered row in one of the document's tables."""
    table = parent.find(name)
    if table is None:
        table = etree.SubElement(parent, name)
    return etree.SubElement(table, "ROW", ROWNUM=str(number))


def package(documents: list[bytes]) -> bytes:
    return b'<?xml version="1.0" encoding="windows-1251"?><Documents>' + b"".join(documents) + b"</Documents>"


def open_till(  # noqa: PLR0913 - the fields of a till
    db: Database,
    location: str = "S001",
    *,
    desk: int = 1,
    opened_on: dt.date = dt.date(2026, 6, 1),
    last_no_before: int = 0,
    closed_on: dt.date | None = None,
) -> Till:
    register_no = 4_000_000_000 + 10 * int(location[1:]) + desk
    db.run(
        "INSERT INTO till.Register (RegisterNo, LocationCode, DeskNo, OpenedOn, LastNoBefore, ClosedOn)"
        " VALUES (%s, %s, %s, %s, %s, %s)",
        *(register_no, location, desk, opened_on, last_no_before, closed_on),
    )
    return Till(register_no, last_no_before)


def send(db: Database, till: Till, numbers: list[int] | None = None) -> tuple[int, int]:
    """Sends these documents of a till, or all of them. Returns how many were new and how many were not."""
    chosen = [till.issued[number] for number in (till.issued if numbers is None else numbers)]
    return send_package(db, package(chosen))


def send_package(db: Database, content: bytes) -> tuple[int, int]:
    [result] = db.rows(
        f"DECLARE @New int, @Known int; EXEC till.TakeDocuments {binary(content)}, @New OUTPUT, @Known OUTPUT;"
        " SELECT @New AS New, @Known AS Known"
    )
    return result["New"], result["Known"]


def binary(content: bytes) -> str:
    """As a literal, because pymssql takes bytes for text when they look like it."""
    return f"0x{content.hex()}"
