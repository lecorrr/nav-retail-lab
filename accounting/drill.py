"""What `make exchange-drill` runs: a month over a bad line.

Every morning Navision tells BAS about one more day, and most of it goes wrong: messages get lost, come twice, or come
after a later one. Half way BAS breaks down, and is restored from a copy that is a few days old. In the end BAS has to
have every document once and as Navision has it.
"""

from __future__ import annotations

import argparse
import datetime as dt
import random
import shutil
import sys
import tempfile
from collections import Counter
from collections.abc import Iterator
from decimal import Decimal
from pathlib import Path

from accountant import Accountant, Row
from exchange import ENOUGH, differences, send, take
from invoices import month
from lxml import etree
from stand_in import StandIn

COPY_IS_OLD = 4  # days


class BadLine:
    """Loses a third of the messages, brings some twice, and some a day or two late."""

    def __init__(self, luck: random.Random) -> None:
        self.luck = luck
        self.on_the_way: list[tuple[int, str]] = []
        self.counted: Counter[str] = Counter()

    def send(self, message: str) -> None:
        self.counted["sent"] += 1
        if self.luck.random() < 1 / 3:
            self.counted["lost"] += 1
            return
        copies = 2 if self.luck.random() < 1 / 4 else 1
        self.counted["came twice"] += copies - 1
        for _ in range(copies):
            delay = self.luck.choice((0, 0, 0, 1, 2))
            self.counted["came late"] += delay > 0
            self.on_the_way.append((delay, message))

    def arrive(self) -> list[str]:
        """What comes today, in any order."""
        here = [message for delay, message in self.on_the_way if delay == 0]
        self.on_the_way = [(delay - 1, message) for delay, message in self.on_the_way if delay > 0]
        self.luck.shuffle(here)
        return here


def days_with_documents(accountant: Accountant, first: dt.date, last: dt.date) -> list[dt.date]:
    [documents] = accountant.ask("EXEC bas.ListDocuments")
    days = {document["Day"] for document in documents if document["Day"]}
    return sorted(day for day in days if first <= day <= last)


def drill(accountant: Accountant, folder: Path, days: list[dt.date], luck: random.Random) -> Counter[str]:
    to_bas, to_navision = BadLine(luck), BadLine(luck)
    file, copies = folder / "bas.sqlite", []
    for number, day in enumerate(days):
        with StandIn(file) as bas:
            to_bas.send(send(accountant, day)[1])
            for message in to_bas.arrive():
                bas.take(message)
            to_navision.send(bas.make())
            for message in to_navision.arrive():
                take(accountant, message)
        copies.append(shutil.copy(file, folder / f"{number}.copy"))
        if number == len(days) // 2:
            shutil.copy(copies[max(0, number - COPY_IS_OLD)], file)
    return to_bas.counted + to_navision.counted


def settle(accountant: Accountant, folder: Path, last: dt.date) -> int:
    """The line works again. Returns how many rounds it took until there was nothing left to say."""
    with StandIn(folder / "bas.sqlite") as bas:
        for rounds in range(1, ENOUGH + 1):
            count, message = send(accountant, last)
            if count == 0 and rounds > 1:
                return rounds - 1
            bas.take(message)
            take(accountant, bas.make())
    raise SystemExit("The two sides did not come to an end.")


def describe(documents: list[Row]) -> Iterator[str]:
    """What BAS has now, by kind, and what the sales in it come to."""
    here = [document for document in documents if document["State"] == "BAS has it"]
    for kind, count in sorted(Counter(document["Kind"] for document in here).items()):
        yield f"  {kind:<14} {count:>6}"
    sales = (etree.fromstring(document["Content"]) for document in here if document["Kind"] == "RetailSales")
    amount = sum((Decimal(value) for day in sales for value in day.xpath("Vat/@Amount")), Decimal())
    yield f"Sales with VAT {amount:,.2f}"


def main(arguments: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("month", type=month, help="such as 2026-11")
    parser.add_argument("--seed", type=int, default=7, help="another one has other accidents")
    chosen = parser.parse_args(arguments)
    first, last = chosen.month
    with Accountant() as accountant, tempfile.TemporaryDirectory() as scratch:
        folder = Path(scratch)
        send(accountant, first - dt.timedelta(days=1))  # so that the documents are up to date
        days = days_with_documents(accountant, first, last)
        if not days:
            print(f"There is nothing to tell about {first:%Y-%m}. Make its tax invoices first.", file=sys.stderr)
            return 1
        counted = drill(accountant, folder, days, random.Random(chosen.seed))  # noqa: S311 - not for secrets
        rounds = settle(accountant, folder, last)
        [documents] = accountant.ask("EXEC bas.ListDocuments")
        with StandIn(folder / "bas.sqlite") as bas:
            differ = differences(documents, bas)
    print(f"{len(days)} days, {counted['sent']} messages in both directions:")
    print(", ".join(f"{counted[what]} {what}" for what in ("lost", "came twice", "came late")))
    print(f"BAS was restored once, from a copy {COPY_IS_OLD} days old.")
    print(f"Rounds until both had said everything, once the line was good again: {rounds}")
    print("\n".join(describe(documents)))
    print(f"{differ} documents differ between Navision and BAS.")
    return 1 if differ else 0


if __name__ == "__main__":
    sys.exit(main())
