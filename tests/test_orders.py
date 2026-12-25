"""A proposal on its way to transfer orders: released, sent, ordered."""

from __future__ import annotations

import json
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


def export(db: Database, proposal: int) -> dict[str, Any]:
    document: dict[str, Any] = json.loads(db.value("EXEC repl.ExportProposal %d", proposal))
    return document


def order(db: Database, proposal: int, **numbers: str) -> None:
    """What comes back from Business Central: the number of the order for each store."""
    lines = [
        {"transferToCode": store, "itemNo": "1001", "variantCode": "", "transferOrderNo": number}
        for store, number in numbers.items()
    ]
    db.run("EXEC repl.RecordTransferOrders %d, %s", proposal, json.dumps(lines))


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


def test_the_proposal_is_sent_with_the_lines_that_got_goods(shops: Company, db: Database, propose: Propose) -> None:
    shops.item("1002")
    shops.sku("S001", item="1002", safety=3)
    propose()
    proposal = release(db)
    assert export(db, proposal) == {
        "proposalNo": proposal,
        "asOfDate": "2026-06-30",
        "proposalLines": [
            {
                "lineNo": number,
                "transferFromCode": "CENTRAL",
                "transferToCode": store,
                "itemNo": "1001",
                "variantCode": "",
                "quantity": 10.0,
            }
            for number, store in [(1, "S001"), (2, "S002")]
        ],
    }


def test_a_long_proposal_is_sent_in_one_piece(company: Company, db: Database, propose: Propose) -> None:
    for number in range(100):
        company.item(f"2{number:03}")
        company.sku("S001", item=f"2{number:03}", safety=1)
        company.post("CENTRAL", 1, AS_OF, item=f"2{number:03}")
    propose()
    assert len(export(db, release(db))["proposalLines"]) == 100


def test_released_proposals_wait_in_a_list(shops: Company, db: Database, propose: Propose) -> None:
    assert db.rows("EXEC repl.ListReleasedProposals") == []
    propose()
    assert db.rows("EXEC repl.ListReleasedProposals") == []
    first = release(db)
    propose()
    shops.post("CENTRAL", 20, AS_OF)
    propose()
    second = release(db)
    waiting = db.rows("EXEC repl.ListReleasedProposals")
    assert [(row["ProposalId"], row["AsOfDate"]) for row in waiting] == [(first, AS_OF), (second, AS_OF)]
    order(db, first, S001="1001", S002="1002")
    assert [row["ProposalId"] for row in db.rows("EXEC repl.ListReleasedProposals")] == [second]


def test_only_a_released_proposal_is_sent(shops: Company, db: Database, propose: Propose) -> None:
    propose()
    draft = db.value("SELECT ProposalId FROM repl.Proposal")
    with pytest.raises(pymssql.Error, match="Only a released proposal"):
        export(db, draft)
    release(db)
    order(db, draft, S001="1001", S002="1002")
    with pytest.raises(pymssql.Error, match="Only a released proposal"):
        export(db, draft)


def test_the_order_numbers_are_kept_with_the_lines(shops: Company, db: Database, propose: Propose) -> None:
    propose()
    order(db, release(db), S001="1001", S002="1002")
    assert statuses(db) == ["Ordered"]
    lines = db.rows("SELECT LocationCode, TransferOrderNo FROM repl.ProposalLine")
    assert {line["LocationCode"]: line["TransferOrderNo"] for line in lines} == {"S001": "1001", "S002": "1002"}


@pytest.mark.parametrize("numbers", [{"S001": "1001"}, {"S001": "1001", "S002": ""}, {"S001": "1001", "S003": "1003"}])
def test_every_line_needs_an_order(shops: Company, db: Database, propose: Propose, numbers: dict[str, str]) -> None:
    propose()
    proposal = release(db)
    with pytest.raises(pymssql.Error, match="have no transfer order"):
        order(db, proposal, **numbers)
    assert statuses(db) == ["Released"]
    assert db.value("SELECT COUNT(TransferOrderNo) FROM repl.ProposalLine") == 0


def test_orders_are_recorded_once(shops: Company, db: Database, propose: Propose) -> None:
    propose()
    proposal = release(db)
    order(db, proposal, S001="1001", S002="1002")
    with pytest.raises(pymssql.Error, match="not waiting for its transfer orders"):
        order(db, proposal, S001="1003", S002="1004")
    with pytest.raises(pymssql.Error, match="Only a draft or a released proposal"):
        db.run("EXEC repl.CancelProposal %d", proposal)


def test_ordered_goods_are_on_their_way(shops: Company, db: Database, propose: Propose) -> None:
    propose()
    proposal = release(db)
    with pytest.raises(pymssql.Error, match="no transfer orders to copy"):
        db.run("EXEC sim.CopyTransferOrders %d", proposal)
    order(db, proposal, S001="1001", S002="1002")
    db.run("EXEC sim.CopyTransferOrders %d", proposal)
    headers = db.rows("SELECT [No_] AS no, [Transfer-to Code] AS store FROM nav.[Transfer Header] ORDER BY [No_]")
    assert [(header["no"], header["store"]) for header in headers] == [("1001", "S001"), ("1002", "S002")]
    assert shares(propose()) == {"S001": (10, 3, 0), "S002": (10, 3, 0)}


def test_the_demo_company_is_told_what_the_proposal_is_about(shops: Company, db: Database, propose: Propose) -> None:
    shops.location("S001")
    shops.location("S002")
    shops.location("S003")  # gets nothing
    shops.insert("Location", {"Code": "TRANSIT", "Name": "On the road", "Use As In-Transit": 1})
    shops.item("1002")
    propose()
    proposal = release(db)

    def told() -> dict[str, Any]:
        document: dict[str, Any] = json.loads(db.value("EXEC sim.ExportMasterData %d", proposal))
        return document

    assert told() == {
        "nextTransferOrderNo": "TO000001",
        "locations": [
            {"code": "CENTRAL", "name": "Location CENTRAL", "isInTransit": False},
            {"code": "S001", "name": "Location S001", "isInTransit": False},
            {"code": "S002", "name": "Location S002", "isInTransit": False},
            {"code": "TRANSIT", "name": "On the road", "isInTransit": True},
        ],
        "routes": [
            {"from": "CENTRAL", "to": "S001", "through": "TRANSIT"},
            {"from": "CENTRAL", "to": "S002", "through": "TRANSIT"},
        ],
        "items": [{"no": "1001", "description": "Item 1001", "unit": "PCS"}],
    }
    for number in ("TO005310", "TO000999", "1001"):
        shops.insert("Transfer Header", {"No_": number})
    assert told()["nextTransferOrderNo"] == "TO005311"
