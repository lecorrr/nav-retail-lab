"""The messages between Navision and BAS as XML. accounting/schemas/exchange.xsd describes them."""

from __future__ import annotations

from collections.abc import Iterator
from functools import cache
from pathlib import Path
from typing import Any, NamedTuple

from lxml import etree

SCHEMA = Path(__file__).parent / "schemas" / "exchange.xsd"
KEYS = {
    "Store": ("Code",),
    "Vendor": ("Code",),
    "GoodsReceived": ("No",),
    "RetailSales": ("Store", "Date"),
}


class NotAMessage(Exception):
    """The text is not what exchange.xsd describes, or not from the side that it should come from."""


class Head(NamedTuple):
    sender: str
    receiver: str
    no: int
    taken_no: int
    confirmed_no: int
    everything: bool = False


@cache
def schema() -> Any:
    return etree.XMLSchema(etree.parse(SCHEMA))


def parse(text: str, sender: str) -> tuple[Head, list[Any]]:
    try:
        root = etree.fromstring(text)
    except etree.XMLSyntaxError as mistake:
        raise NotAMessage(str(mistake)) from mistake
    if not schema().validate(root):
        raise NotAMessage("; ".join(problem.message for problem in list(schema().error_log)[:3]))
    head = Head(
        root.get("From"),
        root.get("To"),
        int(root.get("No")),
        int(root.get("TakenNo")),
        int(root.get("ConfirmedNo")),
        root.get("Everything") in ("true", "1"),
    )
    if head.sender != sender or head.receiver == sender:
        raise NotAMessage(f"This message goes from {head.sender} to {head.receiver}.")
    return head, list(root)


def write(head: Head, body: list[Any]) -> str:
    root = etree.Element(
        "Message",
        From=head.sender,
        To=head.receiver,
        No=str(head.no),
        TakenNo=str(head.taken_no),
        ConfirmedNo=str(head.confirmed_no),
    )
    root.extend(body)
    return str(etree.tostring(root, encoding="unicode"))


def documents(body: list[Any]) -> Iterator[tuple[str, str, str, str]]:
    """Kind, key, day and content of every document. The day is empty for a store or a vendor."""
    for element in body:
        key = " ".join(element.get(name) for name in KEYS[element.tag])
        yield element.tag, key, element.get("Date", ""), etree.tostring(element, encoding="unicode")


def canonical(content: str) -> str:
    """The same text for elements that say the same."""
    return str(etree.canonicalize(content))
