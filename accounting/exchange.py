"""What `make exchange` runs: tells BAS what is new in Navision, and hears what it makes of that.

The two sides share a folder. Each leaves its newest message there in the place of the one before, the way programs of
the BAS family do it. A message may be read twice or never: the next one makes up for it.
"""

from __future__ import annotations

import argparse
import datetime as dt
import sys
from collections import Counter
from pathlib import Path

from accountant import Accountant, Row
from message import canonical, parse
from stand_in import StandIn

FOLDER = Path(__file__).parent / "exchange"
TO_BAS, TO_NAVISION = "Message_NAV_BAS.xml", "Message_BAS_NAV.xml"
ENOUGH = 10  # rounds. Two sides that understand each other need three at most


def send(accountant: Accountant, up_to: dt.date | None = None) -> tuple[int, str]:
    """The next message for BAS, and how many documents are in it."""
    [[message]] = accountant.ask("EXEC bas.MakeMessage %s", up_to)
    parse(message["Message"], sender="NAV")
    return message["Documents"], message["Message"]


def take(accountant: Accountant, text: str) -> Row:
    parse(text, sender="BAS")
    [[result]] = accountant.ask("EXEC bas.TakeMessage %s", text)
    return result


def leave(folder: Path, name: str, text: str) -> None:
    """Puts a message into the folder at once, so that nobody reads half of it."""
    folder.mkdir(parents=True, exist_ok=True)
    unfinished = folder / f"{name}.part"
    unfinished.write_text(text, encoding="utf-8")
    unfinished.replace(folder / name)


def one_round(accountant: Accountant, folder: Path, up_to: dt.date | None) -> int:
    """Takes what BAS has left, and leaves the next message. Returns how many documents went out."""
    if (answer := folder / TO_NAVISION).exists():
        result = take(accountant, answer.read_text(encoding="utf-8"))
        what = {"confirmed": result["Confirmed"], "refused": result["Refused"], "forgotten by BAS": result["Forgotten"]}
        counts = ", ".join(f"{count} {name}" for name, count in what.items() if count)
        print(f"Navision: {result['Outcome']}{': ' + counts if counts else ''}")
    count, text = send(accountant, up_to)
    leave(folder, TO_BAS, text)
    print(f"Navision: sent {count} documents")
    return count


def differences(documents: list[Row], bas: StandIn) -> int:
    """How many documents read differently on the two sides, or are only on one. What was not sent does not count."""
    said = {
        (document["Kind"], document["DocumentKey"]): canonical(document["Content"])
        for document in documents
        if document["State"] in ("sent", "BAS has it")
    }
    there = {(kind, key): canonical(content) for kind, key, content in bas.documents()}
    return sum(said.get(name) != there.get(name) for name in said.keys() | there.keys())


def describe(documents: list[Row]) -> list[str]:
    counted = Counter((document["Kind"], document["State"]) for document in documents)
    lines = [f"  {kind:<14} {state:<13} {count:>6}" for (kind, state), count in sorted(counted.items())]
    refused = [document for document in documents if document["RefusedBecause"]]
    lines += [
        f"  {document['Kind']} {document['DocumentKey']}: {document['RefusedBecause']}" for document in refused[:10]
    ]
    if len(refused) > 10:
        lines.append(f"  and {len(refused) - 10} more")
    return lines


def main(arguments: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--folder", type=Path, default=FOLDER)
    parser.add_argument("--up-to", type=dt.date.fromisoformat, help="keep back what is of a later day")
    parser.add_argument("--again", action="store_true", help="send again what BAS has refused")
    parser.add_argument("--everything", action="store_true", help="send everything there is once more")
    parser.add_argument("--stand-in", action="store_true", help="answer for BAS, from a database in the folder")
    parser.add_argument("--closed-until", default="", help="the last day that is closed in the stand-in")
    chosen = parser.parse_args(arguments)

    with Accountant() as accountant:
        if chosen.again:
            accountant.ask("EXEC bas.SendRefusedAgain")
        if chosen.everything:
            accountant.ask("EXEC bas.SendEverythingAgain")
        one_round(accountant, chosen.folder, chosen.up_to)
        differ = answer_for_bas(accountant, chosen) if chosen.stand_in else 0
        [documents] = accountant.ask("EXEC bas.ListDocuments")
    print("\n".join(["", *describe(documents)]))
    if differ:
        print(f"{differ} documents differ between Navision and BAS.", file=sys.stderr)
    return 1 if differ else 0


def answer_for_bas(accountant: Accountant, chosen: argparse.Namespace) -> int:
    """Lets the stand-in answer until Navision has nothing left to say. Returns how many documents differ then."""
    with StandIn(chosen.folder / "bas.sqlite", chosen.closed_until) as bas:
        for _ in range(ENOUGH):
            print(f"BAS:      {bas.take((chosen.folder / TO_BAS).read_text(encoding='utf-8'))}")
            leave(chosen.folder, TO_NAVISION, bas.make())
            if one_round(accountant, chosen.folder, chosen.up_to) == 0:
                break
        [documents] = accountant.ask("EXEC bas.ListDocuments")
        return differences(documents, bas)


if __name__ == "__main__":
    sys.exit(main())
