"""A tax invoice as the XML file that M.E.Doc imports and the tax service registers: form J1201016, for the sales of a
day to people who are not registered for VAT."""

from __future__ import annotations

import datetime as dt
from collections import defaultdict
from collections.abc import Callable, Iterator
from decimal import ROUND_HALF_UP, Decimal
from functools import cache
from pathlib import Path
from typing import Any

from lxml import etree

type Row = dict[str, Any]

FORM = "J1201016"
SCHEMAS = Path(__file__).parent / "schemas"
XSI = "http://www.w3.org/2001/XMLSchema-instance"
SOFTWARE = "nav-retail-lab"

# What the order on filling in tax invoices (Ministry of Finance, No. 1307) prescribes for the sales of a day.
KEPT_BECAUSE = "11"
BUYER = "Неплатник"
BUYER_NO = "100000000000"
WITHOUT_VAT = "Без ПДВ"
FROM_REGISTER_OF_COMPANIES = "1"

# The fields with the sum of the bases and the sum of the VAT, by the code of the rate.
TOTALS = {20: ("R01G7", "R03G7"), 7: ("R01G109", "R03G109"), 14: ("R01G14", "R03G14"), 903: ("R01G10", None)}


class NotValid(Exception):
    """The file is not what the tax service's schema asks for."""


def file_name(head: Row) -> str:
    """The name that the tax service's standard for electronic documents gives it. Its parts repeat the head."""
    day, office = head["Day"], head["TaxOfficeCode"]
    return f"{office:04}{head['CompanyNo']:0>10}{FORM}100{head['InvoiceNo']:07}1{day:%m%Y}{office:04}.xml"


def build(head: Row, lines: list[Row]) -> bytes:
    """The content of the file: one invoice with its lines, as vat.ReadInvoice returns them."""
    root = etree.Element("DECLAR", nsmap={"xsi": XSI})
    root.set(f"{{{XSI}}}noNamespaceSchemaLocation", f"{FORM}.XSD")
    fill(etree.SubElement(root, "DECLARHEAD"), about_document(head))
    body = etree.SubElement(root, "DECLARBODY")
    fill(body, about_seller_and_buyer(head))
    fill(body, totals(lines))
    fill_columns(body, lines)
    fill(body, [("HBOS", head["SignerName"]), ("HKBOS", head["SignerTaxNo"]), ("R003G10S", head["LegalBasis"])])
    content = bytes(etree.tostring(root, encoding="windows-1251", xml_declaration=True, pretty_print=True))
    check(content)
    return content


def check(content: bytes) -> None:
    if not schema().validate(etree.fromstring(content)):
        problems = [f"{problem.path}: {problem.message}" for problem in schema().error_log]
        raise NotValid("\n".join(problems[:5]))


@cache
def schema() -> Any:
    return etree.XMLSchema(etree.parse(SCHEMAS / f"{FORM}.xsd"))


def fill(parent: Any, fields: list[tuple[str, object]]) -> None:
    """Adds the fields that have a value."""
    for name, value in fields:
        if value is not None:
            etree.SubElement(parent, name).text = str(value)


def about_document(head: Row) -> list[tuple[str, object]]:
    region, district = divmod(head["TaxOfficeCode"], 100)
    return [
        ("TIN", head["CompanyNo"]),
        ("C_DOC", FORM[:3]),
        ("C_DOC_SUB", FORM[3:6]),
        ("C_DOC_VER", FORM[6:]),
        ("C_DOC_TYPE", 0),
        ("C_DOC_CNT", head["InvoiceNo"]),
        ("C_REG", region),
        ("C_RAJ", district),
        ("PERIOD_MONTH", head["Day"].month),
        ("PERIOD_TYPE", 1),
        ("PERIOD_YEAR", head["Day"].year),
        ("C_STI_ORIG", head["TaxOfficeCode"]),
        ("C_DOC_STAN", 1),
        ("D_FILL", date(head["MadeOn"])),
        ("SOFTWARE", SOFTWARE),
    ]


def about_seller_and_buyer(head: Row) -> list[tuple[str, object]]:
    return [
        ("R03G10S", WITHOUT_VAT if head["IsExempt"] else None),
        ("HORIG1", 1),
        ("HTYPR", KEPT_BECAUSE),
        ("HFILL", date(head["Day"])),
        ("HNUM", head["InvoiceNo"]),
        ("HNAMESEL", head["CompanyName"]),
        ("HNAMEBUY", BUYER),
        ("HKSEL", head["VatNo"]),
        ("HTINSEL", head["CompanyNo"]),
        ("HKS", FROM_REGISTER_OF_COMPANIES),
        ("HKBUY", BUYER_NO),
    ]


def totals(lines: list[Row]) -> list[tuple[str, object]]:
    """Section A of the form, in the order of the schema: everything with VAT, the VAT, and the bases."""
    base: dict[int, Decimal] = defaultdict(Decimal)
    vat: dict[int, Decimal] = defaultdict(Decimal)
    for line in lines:
        base[line["RateCode"]] += line["BaseAmount"]
        vat[line["RateCode"]] += line["VatAmount"]
    rounded = {code: vat[code].quantize(Decimal("0.01"), ROUND_HALF_UP) for code in vat if code != 903}
    fields: list[tuple[str, object]] = [("R04G11", money(sum(base.values(), Decimal()) + sum(rounded.values())))]
    if rounded:
        fields.append(("R03G11", money(sum(rounded.values(), Decimal()))))
    fields += [(name, money(rounded[code])) for code, (_, name) in TOTALS.items() if name and code in rounded]
    return fields + [(name, money(base[code])) for code, (name, _) in TOTALS.items() if code in base]


def fill_columns(body: Any, lines: list[Row]) -> None:
    """Section B, which the form wants column by column and not line by line."""
    columns: list[tuple[str, Callable[[Row], object]]] = [
        ("RXXXXG3S", lambda line: line["Description"]),
        ("RXXXXG4", lambda line: line["TariffNo"]),
        ("RXXXXG32", lambda line: 1 if line["IsImported"] else None),
        ("RXXXXG4S", lambda line: line["UnitName"]),
        ("RXXXXG105_2S", lambda line: line["UnitCode"]),
        ("RXXXXG5", lambda line: plain(line["Quantity"])),
        ("RXXXXG6", lambda line: plain(line["UnitPrice"])),
        ("RXXXXG008", lambda line: line["RateCode"]),
        ("RXXXXG009", lambda line: line["BenefitCode"]),
        ("RXXXXG010", lambda line: money(line["BaseAmount"])),
        ("RXXXXG11_10", lambda line: None if line["RateCode"] == 903 else plain(line["VatAmount"])),
    ]
    for name, value_of in columns:
        for line, value in with_values(lines, value_of):
            field = etree.SubElement(body, name, ROWNUM=str(line["Position"]))
            field.text = str(value)


def with_values(lines: list[Row], value_of: Callable[[Row], object]) -> Iterator[tuple[Row, object]]:
    for line in lines:
        if (value := value_of(line)) is not None:
            yield line, value


def date(day: dt.date) -> str:
    return f"{day:%d%m%Y}"


def money(amount: Decimal | int) -> str:
    return f"{amount:.2f}"


def plain(number: Decimal) -> str:
    """Without zeros at the end, and never as 5E+2."""
    return f"{number.normalize():f}"
