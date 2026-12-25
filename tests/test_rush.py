"""`make rush`: a web shop with many customers at once."""

from __future__ import annotations

from collections import Counter

import pytest
import rush
from conftest import AS_OF, COMPANY_DB, Company, Database


@pytest.fixture
def store(company: Company, db: Database, monkeypatch: pytest.MonkeyPatch) -> Company:
    """S001 has four pieces of one item and three of another. It has plenty of a third."""
    monkeypatch.setenv("NAVLAB_DATABASE", COMPANY_DB)
    db.run("UPDATE nav.[Item] SET [Unit Price] = 100")
    company.location("S001")
    company.item("1002", price=50)
    company.item("1003", price=10)
    company.customer("WEB")
    db.run("INSERT INTO web.ServingLocation VALUES (N'S001', 1, 0, 3)")
    for item, quantity in (("1001", 4), ("1002", 3), ("1003", 500)):
        company.post("S001", quantity, AS_OF, item=item)
    db.run("EXEC web.RefreshOffers")
    return company


def test_the_last_pieces_go_to_whoever_was_first(
    store: Company, db: Database, capsys: pytest.CaptureFixture[str]
) -> None:
    assert rush.main(["--customers", "40", "--at-once", "8", "--keep"]) == 0
    printed = capsys.readouterr().out
    assert "Every piece was promised once or is still there." in printed
    assert [row.split()[0] for row in printed.splitlines()[1:3]] == ["1001", "1002"]
    promised = db.rows("SELECT ItemNo, SUM(Quantity) AS Quantity FROM web.WebOrderLine GROUP BY ItemNo ORDER BY ItemNo")
    # Somebody may want two pieces when one is left, but forty customers do not leave more than that.
    assert [row["ItemNo"] for row in promised] == ["1001", "1002"]
    assert 3 <= promised[0]["Quantity"] <= 4
    assert 2 <= promised[1]["Quantity"] <= 3


def test_afterwards_the_goods_are_free_again(store: Company, db: Database) -> None:
    assert rush.main(["--customers", "10", "--at-once", "4"]) == 0
    assert db.rows("SELECT DISTINCT Status FROM web.WebOrder") == [{"Status": "Cancelled"}]
    assert db.value("SELECT COUNT(*) FROM stock.Promised") == 0


def test_a_place_without_scarce_goods(store: Company, capsys: pytest.CaptureFixture[str]) -> None:
    assert rush.main(["--place", "S002"]) == 1
    assert "S002 offers nothing" in capsys.readouterr().err


def test_a_piece_that_is_promised_twice_or_gone_is_noticed() -> None:
    there = {"1001": 3, "1002": 3, "1003": 3}
    left = {"1001": 0, "1002": 0, "1003": 1}
    [twice, gone] = rush.faults(there, Counter({"1001": 4, "1002": 2, "1003": 2}), left)
    assert twice == "1001: 3 were there, 4 are promised and 0 are left"
    assert gone == "1002: 3 were there, 2 are promised and 0 are left"
