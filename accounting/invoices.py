"""What `make invoices` runs: the daily tax invoices of a month, as files for M.E.Doc.

Making them again changes nothing. A day whose receipts are not all here waits, and the list says what for. It is an
error when receipts have come for a day that has its invoice already.
"""

from __future__ import annotations

import argparse
import calendar
import datetime as dt
import sys
from collections.abc import Iterator
from itertools import groupby
from pathlib import Path

from accountant import Accountant, Row
from tax_invoice import build, file_name

FOLDER = Path(__file__).parent / "invoices"


def month(text: str) -> tuple[dt.date, dt.date]:
    """The first and the last day of a month."""
    try:
        first = dt.date.fromisoformat(f"{text}-01")
    except ValueError as mistake:
        raise argparse.ArgumentTypeError(f"{text!r} is not a month. Write it as 2026-11.") from mistake
    return first, first.replace(day=calendar.monthrange(first.year, first.month)[1])


def write(folder: Path, accountant: Accountant, invoice: Row) -> Path:
    [head], lines = accountant.ask("EXEC vat.ReadInvoice %d", invoice["InvoiceId"])
    file = folder / file_name(head)
    unfinished = file.with_suffix(".part")
    unfinished.write_bytes(build(head, lines))
    unfinished.replace(file)
    return file


def describe(days: list[Row]) -> Iterator[str]:
    """A line for every invoice, and one for the days next to each other that wait for the same."""
    for reason, group in groupby(
        days, key=lambda day: (day["State"], day["WaitsFor"]) if not day["InvoiceNo"] else day
    ):
        same = list(group)
        first, last = same[0], same[-1]
        if first["InvoiceNo"]:
            yield (
                f"{first['Day']}  No. {first['InvoiceNo']:<5} {first['Lines']:>5} lines"
                f" {first['Takings']:>14,.2f} with VAT {first['VatAmount']:>12,.2f}   register by {first['RegisterBy']}"
                f"{'   free of VAT' if first['IsExempt'] else ''}"
            )
        else:
            period = str(first["Day"]) if first is last else f"{first['Day']} to {last['Day']}"
            yield f"{period}  {': '.join(filter(None, reason))}"


def came_too_late(days: list[Row]) -> list[str]:
    """The invoices that no longer have everything the tax service knows about."""
    late = {day["Day"]: day["ComeSince"] for day in days if day["State"] == "receipts changed"}
    return [f"{day}  receipts over {amount:,.2f} came after its invoice was made" for day, amount in late.items()]


def main(arguments: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("month", type=month, help="such as 2026-11")
    parser.add_argument("--folder", type=Path, default=FOLDER)
    chosen = parser.parse_args(arguments)
    first, last = chosen.month
    folder = chosen.folder / f"{first:%Y-%m}"
    with Accountant() as accountant:
        [days] = accountant.ask("EXEC vat.MakeInvoices %s, %s", first, last)
        invoices = [day for day in days if day["InvoiceId"] is not None]
        if invoices:
            folder.mkdir(parents=True, exist_ok=True)
        for invoice in invoices:
            write(folder, accountant, invoice)
    print("\n".join(describe(days)))
    waiting = sum(day["State"] == "waits" for day in days)
    new = sum(day["State"] == "made" for day in invoices)
    print(f"\n{len(invoices)} tax invoices, {new} of them new; {waiting} days wait.")
    if invoices:
        takings, vat = (sum(day[name] for day in invoices) for name in ("Takings", "VatAmount"))
        print(f"Together {takings:,.2f} with VAT {vat:,.2f}. The files are in {folder}")
    if late := came_too_late(days):
        print("\n".join([*late, "Such an invoice has to be adjusted."]), file=sys.stderr)
    return 1 if late else 0


if __name__ == "__main__":
    sys.exit(main())
