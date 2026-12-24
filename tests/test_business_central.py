"""Proposals on their way to a running Business Central and back. `make bc-up` starts one, and `make bc-test` runs this
after the extension's own tests."""

from __future__ import annotations

import datetime as dt
import os
import subprocess
import sys
import threading
import urllib.error
import urllib.request
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import Any

import pytest
from business_central import ApiError, BusinessCentral, message_in
from conftest import COMPANY_DB, Company, Database, Propose
from lab_transfer import LabProposals
from send_proposals import DifferentProposal, Proposals, connect, send, send_all

TOOLS = Path(__file__).parents[1] / "business-central" / "tools"
CREATE_ORDERS = "Microsoft.NAV.createTransferOrders"
# Far from the numbers that the lab's own proposals get. The tests share their Business Central with `make transfer`.
FIRST_PROPOSAL = 1_000_001
# The licence of the demo company takes dates from November to February only.
CHRISTMAS = dt.date(2026, 12, 20)


class Killed(BaseException):
    """The program is gone. Not an Exception, so that no handler takes it for a failed call."""


class KilledAfter:
    """Stands between a program and its ports, and stops the program right after its n-th call to one of them."""

    def __init__(self, calls: int) -> None:
        self.calls_left = calls

    def around(self, port: object) -> Any:
        return _Port(self, port)


class _Port:
    def __init__(self, killer: KilledAfter, port: object) -> None:
        self._killer, self._port = killer, port

    def __getattr__(self, name: str) -> Callable[..., Any]:
        def call(*arguments: Any) -> Any:
            answer = getattr(self._port, name)(*arguments)
            self._killer.calls_left -= 1
            if self._killer.calls_left == 0:
                raise Killed
            return answer

        return call


@pytest.fixture
def bc() -> BusinessCentral:
    return BusinessCentral.from_environment()


@pytest.fixture
def lab(server: None) -> Iterator[LabProposals]:
    proposals = LabProposals(connect("sa", COMPANY_DB))
    yield proposals
    proposals.connection.close()


@pytest.fixture
def planner(server: None) -> Iterator[Proposals]:
    proposals = Proposals(connect("nav_planner", COMPANY_DB))
    yield proposals
    proposals.connection.close()


@pytest.fixture
def released(company: Company, db: Database, propose: Propose, bc: BusinessCentral, lab: LabProposals) -> int:
    """A proposal for two stores and two items, ten pieces each. Business Central has heard of the stores and the
    items, but not of the proposal."""
    company.insert("Location", {"Code": "TRANSIT", "Name": "On the road", "Use As In-Transit": 1})
    company.location("S001")
    company.location("S002")
    company.item("1002")
    for item in ("1001", "1002"):
        company.post("CENTRAL", 20, CHRISTMAS, item=item)
        for store in ("S001", "S002"):
            company.sku(store, item=item, safety=10)
    db.run("UPDATE nav.[Item] SET [Base Unit of Measure] = N'ШТ', [Description] = CONCAT(N'Іграшка ', [No_])")
    newest = bc.get_all("proposals?$orderby=proposalNo%20desc&$top=1")
    used = max([FIRST_PROPOSAL, *(row["proposalNo"] for row in newest)])
    db.run(f"DBCC CHECKIDENT (N'repl.Proposal', RESEED, {used + 1}) WITH NO_INFOMSGS")
    propose(CHRISTMAS)
    proposal = int(db.value("EXEC repl.ReleaseProposal"))
    lab.load_master_data(bc, proposal)
    return proposal


def status(db: Database, proposal: int) -> str:
    return str(db.value("SELECT Status FROM repl.Proposal WHERE ProposalId = %d", proposal))


def recorded(db: Database, proposal: int) -> list[tuple[str, str, int, str]]:
    """The lines in SQL Server: store, item, quantity and order."""
    rows = db.rows("SELECT * FROM repl.ProposalLine WHERE ProposalId = %d ORDER BY LocationCode, ItemNo", proposal)
    return [(row["LocationCode"], row["ItemNo"], int(row["AllocatedQty"]), row["TransferOrderNo"]) for row in rows]


def copied(db: Database) -> list[tuple[str, str, int, str]]:
    """The same from the transfer orders in Navision's tables."""
    rows = db.rows(
        "SELECT [Transfer-to Code] AS store, [Item No_] AS item, [Quantity] AS quantity, [Document No_] AS no"
        " FROM nav.[Transfer Line] ORDER BY [Transfer-to Code], [Item No_]"
    )
    return [(row["store"], row["item"], int(row["quantity"]), row["no"]) for row in rows]


def open_orders(bc: BusinessCentral, proposal: int) -> int:
    """How many orders of the proposal there are in Business Central."""
    [row] = bc.get_all(f"proposals?$filter=proposalNo%20eq%20{proposal}")
    return int(row["openTransferOrders"])


def test_a_proposal_comes_back_with_its_orders(
    db: Database, planner: Proposals, bc: BusinessCentral, released: int
) -> None:
    [first, second] = send(planner, bc, released)
    assert recorded(db, released) == [
        ("S001", "1001", 10, first),
        ("S001", "1002", 10, first),
        ("S002", "1001", 10, second),
        ("S002", "1002", 10, second),
    ]
    assert status(db, released) == "Ordered"
    assert open_orders(bc, released) == 2


# Seven calls take a proposal there and back, and one before them lists it.
@pytest.mark.parametrize("calls", range(1, 9))
def test_a_program_that_was_killed_is_simply_started_again(
    db: Database, lab: LabProposals, bc: BusinessCentral, released: int, calls: int
) -> None:
    killer = KilledAfter(calls)
    with pytest.raises(Killed):
        send_all(killer.around(lab), killer.around(bc))
    assert send_all(lab, bc) == 0
    assert status(db, released) == "Ordered"
    assert open_orders(bc, released) == 2
    assert copied(db) == recorded(db, released)
    assert len(copied(db)) == 4


def test_orders_asked_for_four_times_at_once_are_created_once(
    planner: Proposals, bc: BusinessCentral, released: int
) -> None:
    bc.post("proposals", planner.export(released))
    errors: list[ApiError] = []
    start = threading.Barrier(4)

    def ask() -> None:
        start.wait()
        try:
            bc.post(f"proposals({released})/{CREATE_ORDERS}")
        except ApiError as error:
            errors.append(error)

    threads = [threading.Thread(target=ask) for _ in range(4)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    assert errors == []
    assert open_orders(bc, released) == 2


def test_what_stands_in_the_way_is_said_and_nothing_is_recorded(
    db: Database, planner: Proposals, bc: BusinessCentral, released: int
) -> None:
    db.run("UPDATE repl.ProposalLine SET ItemNo = N'UNKNOWN' WHERE ItemNo = N'1002' AND LocationCode = N'S002'")
    with pytest.raises(ApiError, match=f"Problems in proposal {released}: 1.\r\nLine 4: there is no item UNKNOWN."):
        send(planner, bc, released)
    assert status(db, released) == "Released"
    assert open_orders(bc, released) == 0


def test_a_different_proposal_under_the_same_number_is_noticed(
    db: Database, planner: Proposals, bc: BusinessCentral, released: int
) -> None:
    different = planner.export(released)
    different["proposalLines"][0]["quantity"] = 9
    bc.post("proposals", different)
    with pytest.raises(DifferentProposal):
        send(planner, bc, released)
    assert status(db, released) == "Released"
    assert open_orders(bc, released) == 0


@pytest.mark.parametrize("entity", ["proposals({})", "proposalLines({},1)"])
@pytest.mark.parametrize("method", ["PATCH", "DELETE"])
def test_nobody_changes_a_proposal_from_outside(
    planner: Proposals, bc: BusinessCentral, released: int, method: str, entity: str
) -> None:
    bc.post("proposals", planner.export(released))
    request = urllib.request.Request(  # noqa: S310 - the address comes from the settings
        bc.address(entity.format(released)),
        method=method,
        data=b"{}",
        headers={"Authorization": bc.authorization, "Content-Type": "application/json", "If-Match": "*"},
    )
    with pytest.raises(urllib.error.HTTPError) as refusal:
        urllib.request.urlopen(request, timeout=60)  # noqa: S310
    assert "does not support" in message_in(refusal.value.read())


def test_a_wrong_password_is_refused() -> None:
    stranger = BusinessCentral(os.environ["BC_API"], "CRONUS", "LAB", "Wrong-1")
    with pytest.raises(ApiError, match="rejected the client credentials"):
        stranger.get_all("proposals")


def test_without_business_central_the_program_says_so_and_the_proposal_waits(db: Database, released: int) -> None:
    done = subprocess.run(  # noqa: S603 - the program in this repository
        [sys.executable, str(TOOLS / "send_proposals.py")],
        env=os.environ | {"NAVLAB_DATABASE": COMPANY_DB, "BC_API": "http://127.0.0.1:9/BC/api"},
        capture_output=True,
        text=True,
        timeout=60,
        check=False,
    )
    assert done.returncode == 1
    assert done.stderr.startswith("Business Central cannot be reached: ")
    assert "Traceback" not in done.stderr
    assert status(db, released) == "Released"
