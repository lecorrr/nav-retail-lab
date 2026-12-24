"""A proposal that a planner releases."""

from __future__ import annotations

from typing import Any

import pymssql
import pytest
from conftest import AS_OF, Company, Database, Propose, Row


@pytest.fixture
def shops(company: Company) -> Company:
    """Two stores that sell one a day and have nothing left, and 20 in the warehouse for the 26 they need."""
    company.post("CENTRAL", 20, AS_OF)
    company.store("S001", sold=56, left=0)
    company.store("S002", sold=56, left=0)
    return company


def statuses(db: Database) -> list[str]:
    return [row["Status"] for row in db.rows("SELECT Status FROM repl.Proposal ORDER BY ProposalId")]


def release(db: Database) -> int:
    return int(db.value("EXEC repl.ReleaseProposal"))


def test_the_newest_draft_is_released(shops: Company, db: Database, propose: Propose) -> None:
    propose()
    propose()
    proposal = release(db)
    assert statuses(db) == ["Cancelled", "Released"]
    [row] = db.rows("SELECT * FROM repl.Proposal WHERE Status = 'Released'")
    assert (row["ProposalId"], row["ReleasedBy"]) == (proposal, "sa")
    assert row["ReleasedAt"] >= row["CreatedAt"]


def test_other_drafts_are_cancelled_because_they_counted_on_the_same_goods(
    shops: Company, db: Database, propose: Propose
) -> None:
    propose(AS_OF.replace(day=29))
    propose()
    release(db)
    assert statuses(db) == ["Cancelled", "Released"]


def test_there_has_to_be_a_draft_to_release(shops: Company, db: Database, propose: Propose) -> None:
    propose()
    proposal = release(db)
    for again in ("EXEC repl.ReleaseProposal", f"EXEC repl.ReleaseProposal {proposal}"):
        with pytest.raises(pymssql.Error, match="no such draft"):
            db.run(again)


def test_a_proposal_without_goods_is_not_released(company: Company, db: Database, propose: Propose) -> None:
    company.store("S001", sold=56, left=0)
    propose()
    with pytest.raises(pymssql.Error, match="nothing to give"):
        db.run("EXEC repl.ReleaseProposal")
    assert statuses(db) == ["Draft"]


def test_a_release_waits_for_a_calculation_to_end(
    shops: Company, db: Database, second_connection: Database, propose: Propose
) -> None:
    propose()
    second_connection.run("BEGIN TRANSACTION")
    second_connection.run(
        "EXEC sp_getapplock @Resource = N'repl.CreateProposal', @LockMode = 'Exclusive', @LockOwner = 'Transaction'"
    )
    with pytest.raises(pymssql.Error, match="Another proposal is being calculated"):
        db.run("EXEC repl.ReleaseProposal")
    second_connection.run("ROLLBACK TRANSACTION")
    assert statuses(db) == ["Draft"]


def shares(lines: dict[str, Row]) -> dict[str, tuple[Any, ...]]:
    return {store: (line["IncomingQty"], line["NeededQty"], line["AllocatedQty"]) for store, line in lines.items()}


def test_released_goods_are_neither_asked_for_nor_given_again(shops: Company, db: Database, propose: Propose) -> None:
    assert shares(propose()) == {"S001": (0, 13, 10), "S002": (0, 13, 10)}
    release(db)
    # Three more for each, and the warehouse has none left.
    assert shares(propose()) == {"S001": (10, 3, 0), "S002": (10, 3, 0)}


def test_goods_of_a_cancelled_release_can_be_given_again(shops: Company, db: Database, propose: Propose) -> None:
    propose()
    db.run("EXEC repl.CancelProposal %d", release(db))
    assert shares(propose()) == {"S001": (0, 13, 10), "S002": (0, 13, 10)}
