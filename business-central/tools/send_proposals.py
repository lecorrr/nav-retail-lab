"""Takes the released proposals to Business Central, has it create the transfer orders, and records their numbers.

It can break off anywhere and be started again. Every step looks first at what is there already, so that nothing is
sent, ordered or recorded twice.
"""

from __future__ import annotations

import json
import os
import sys
from collections.abc import Callable
from typing import Any

import pymssql
from business_central import ApiError, BusinessCentral, Document


class DifferentProposal(Exception):
    """Business Central has another proposal under the same number, as after one of the databases was restored."""


def connect(login: str, database: str = "") -> pymssql.Connection:
    return pymssql.connect(
        server=os.environ.get("NAVLAB_HOST", "127.0.0.1"),
        port=os.environ.get("NAVLAB_PORT", "14330"),
        user=login,
        password=os.environ["MSSQL_SA_PASSWORD" if login == "sa" else f"{login.upper()}_PASSWORD"],
        database=database or os.environ.get("NAVLAB_DATABASE", "nav_lab"),
        autocommit=True,
        login_timeout=10,
        timeout=600,
    )


class Proposals:
    """The proposals in SQL Server, through the procedures that a planner may run."""

    def __init__(self, connection: pymssql.Connection) -> None:
        self.connection = connection

    def released(self) -> list[int]:
        return [row[0] for row in self.execute("EXEC repl.ListReleasedProposals")]

    def export(self, proposal: int) -> Document:
        [[text]] = self.execute("EXEC repl.ExportProposal %d", proposal)
        document: Document = json.loads(text)
        return document

    def record_orders(self, proposal: int, lines: list[Document]) -> None:
        self.execute("EXEC repl.RecordTransferOrders %d, %s", proposal, json.dumps(lines))

    def execute(self, sql: str, *values: int | str) -> list[tuple[Any, ...]]:
        with self.connection.cursor() as cursor:
            cursor.execute(sql, values)
            return list(cursor.fetchall()) if cursor.description else []


def send(proposals: Proposals, bc: BusinessCentral, proposal: int) -> list[str]:
    """Returns the numbers of the transfer orders."""
    document = proposals.export(proposal)
    lines = get_lines(bc, proposal)
    if not lines:
        bc.post("proposals", document)
        lines = get_lines(bc, proposal)
    if quantities(lines) != quantities(document["proposalLines"]):
        raise DifferentProposal("Business Central has a proposal with this number and other lines.")
    if not all(line["transferOrderNo"] for line in lines):
        bc.post(f"proposals({proposal})/Microsoft.NAV.createTransferOrders")
        lines = get_lines(bc, proposal)
    proposals.record_orders(proposal, lines)
    return sorted({line["transferOrderNo"] for line in lines})


def get_lines(bc: BusinessCentral, proposal: int) -> list[Document]:
    """Empty if the proposal has not arrived. It arrives with all of its lines or not at all."""
    return bc.get_all(f"proposalLines?$filter=proposalNo%20eq%20{proposal}")


def quantities(lines: list[Document]) -> dict[tuple[str, ...], float]:
    """How much of what goes from where to where."""
    route_and_item = ("transferFromCode", "transferToCode", "itemNo", "variantCode")
    return {tuple(line[name] for name in route_and_item): float(line["quantity"]) for line in lines}


def send_all(proposals: Proposals, bc: BusinessCentral) -> int:
    """Sends what waits, and returns the exit code: 1 if a proposal did not get through. The others still do."""
    waiting = proposals.released()
    if not waiting:
        print("No proposal has been released.")
    exit_code = 0
    for proposal in waiting:
        try:
            orders = send(proposals, bc, proposal)
            print(f"Proposal {proposal}: {len(orders)} transfer orders, {orders[0]} to {orders[-1]}")
        except (ApiError, DifferentProposal) as error:
            print(f"Proposal {proposal}: {error}", file=sys.stderr)
            exit_code = 1
    return exit_code


def main() -> int:
    return send_all(Proposals(connect("nav_planner")), BusinessCentral.from_environment())


def run(program: Callable[[], int]) -> None:
    """Ends with a sentence instead of a traceback when one of the two servers is not there."""
    try:
        sys.exit(program())
    except OSError as error:
        sys.exit(f"Business Central cannot be reached: {error}")
    except pymssql.Error as error:
        sys.exit(f"SQL Server: {error}")


if __name__ == "__main__":
    run(main)
