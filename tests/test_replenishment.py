"""repl.CreateProposal, one test per rule. With the default settings the goods have to last 13 days:
7 to the next proposal, 3 for its delivery, 3 to be safe. History is 56 days."""

from __future__ import annotations

import datetime as dt
from decimal import Decimal

import pymssql
import pytest
from conftest import AS_OF, Company, Database, Propose
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st

DAY = dt.timedelta(days=1)


def test_stock_that_lasts_until_the_next_delivery_needs_nothing(company: Company, propose: Propose) -> None:
    company.store("S001", sold=56, left=13)
    assert propose() == {}


def test_need_is_what_is_missing_from_the_days_to_cover(company: Company, propose: Propose) -> None:
    company.post("CENTRAL", 100, AS_OF)
    company.store("S001", sold=112, left=6)
    line = propose()["S001"]
    assert (line["DailyDemand"], line["TargetQty"]) == (2, 26)
    assert (line["NeededQty"], line["AllocatedQty"]) == (20, 20)


def test_need_is_rounded_up_to_whole_packs(company: Company, propose: Propose) -> None:
    company.post("CENTRAL", 100, AS_OF)
    company.store("S001", sold=56, left=4, pack=6)
    assert propose()["S001"]["NeededQty"] == 12


def test_a_target_equal_to_the_stock_needs_nothing(company: Company, propose: Propose) -> None:
    # 12 sold in 52 days is 0.23077 a day; times 13 days that is 3.00001 if the average is rounded first.
    company.sku("S001", pack=5)
    company.post("S001", 15, AS_OF - 51 * DAY)
    company.post("S001", -12, AS_OF)
    assert propose() == {}


def test_goods_on_their_way_count_as_stock(company: Company, propose: Propose) -> None:
    company.post("CENTRAL", 100, AS_OF)
    company.store("S001", sold=56, left=0)
    company.transfer_line("S001", in_transit=4, outstanding=5)
    line = propose()["S001"]
    assert (line["IncomingQty"], line["NeededQty"]) == (9, 4)


def test_days_without_stock_do_not_lower_the_demand(company: Company, propose: Propose) -> None:
    # In stock for the first 14 days of the history only, and sold out on the last of them.
    company.sku("S001")
    company.post("S001", 28, AS_OF - 60 * DAY)
    company.post("S001", -28, AS_OF - 42 * DAY)
    line = propose()["S001"]
    assert (line["DaysInStock"], line["DailyDemand"]) == (14, 2)


def test_a_shelf_filled_again_counts_from_that_day(company: Company, propose: Propose) -> None:
    company.sku("S001")
    company.post("S001", 10, AS_OF - 60 * DAY)
    company.post("S001", -10, AS_OF - 55 * DAY)  # the first day of the history
    company.post("S001", 10, AS_OF - 19 * DAY)
    company.post("S001", -10, AS_OF)
    line = propose()["S001"]
    assert (line["SoldQty"], line["DaysInStock"], line["DailyDemand"]) == (20, 21, Decimal("0.95238"))


def test_goods_nobody_bought_were_in_stock_all_along(company: Company, propose: Propose) -> None:
    company.sku("S001", safety=5)
    company.post("S001", 2, AS_OF - 90 * DAY)
    line = propose()["S001"]
    assert (line["DaysInStock"], line["DailyDemand"], line["NeededQty"]) == (56, 0, 3)


def test_a_day_or_two_in_stock_are_averaged_over_a_week(company: Company, propose: Propose) -> None:
    company.sku("S001")
    company.post("S001", 7, AS_OF)
    company.post("S001", -7, AS_OF)
    line = propose()["S001"]
    assert (line["DaysInStock"], line["DailyDemand"], line["NeededQty"]) == (1, 1, 13)


def test_a_return_lowers_the_demand(company: Company, propose: Propose) -> None:
    company.store("S001", sold=112, left=0)
    company.post("S001", 56, AS_OF, entry_type=1)
    company.post("S001", -56, AS_OF, entry_type=3)
    assert propose()["S001"]["DailyDemand"] == 1


def test_safety_stock_is_the_least_a_store_should_have(company: Company, propose: Propose) -> None:
    company.post("CENTRAL", 100, AS_OF)
    company.sku("S001", safety=5, pack=2)
    line = propose()["S001"]
    assert (line["SoldQty"], line["TargetQty"], line["AllocatedQty"]) == (0, 5, 6)


def test_entries_after_the_day_do_not_count(company: Company, propose: Propose) -> None:
    company.post("CENTRAL", 100, AS_OF)
    company.store("S001", sold=56, left=0)
    company.post("S001", 50, AS_OF + DAY)
    company.post("S001", -20, AS_OF + DAY)
    line = propose()["S001"]
    assert (line["SoldQty"], line["OnHandQty"], line["NeededQty"]) == (56, 0, 13)


def test_blocked_and_purchased_items_are_left_out(company: Company, propose: Propose) -> None:
    company.item("1002", blocked=True)
    company.item("1003")
    company.sku("S001", item="1002", safety=5)
    company.sku("S001", item="1003", safety=5, system=0)
    assert propose() == {}


def test_scarce_goods_go_to_the_store_that_runs_out_first(company: Company, propose: Propose) -> None:
    company.post("CENTRAL", 4, AS_OF)
    company.store("S001", sold=56, left=8, pack=4)
    company.store("S002", sold=56, left=2, pack=4)
    lines = propose()
    assert {code: line["AllocatedQty"] for code, line in lines.items()} == {"S001": 0, "S002": 4}


def test_scarce_goods_are_shared_pack_by_pack(company: Company, propose: Propose) -> None:
    # Both need 12. First come, first served would give the first store everything.
    company.post("CENTRAL", 12, AS_OF)
    company.store("S001", sold=56, left=1, pack=2)
    company.store("S002", sold=56, left=1, pack=2)
    lines = propose()
    assert {code: line["AllocatedQty"] for code, line in lines.items()} == {"S001": 6, "S002": 6}


def test_goods_promised_to_other_orders_are_not_given_again(company: Company, propose: Propose) -> None:
    company.post("CENTRAL", 20, AS_OF)
    company.transfer_line("S002", outstanding=15)
    company.store("S001", sold=56, left=0)
    assert propose()["S001"]["AllocatedQty"] == 5


def test_the_warehouse_keeps_its_own_safety_stock(company: Company, propose: Propose) -> None:
    company.sku("CENTRAL", safety=12, system=0, source="")
    company.post("CENTRAL", 20, AS_OF)
    company.store("S001", sold=56, left=0)
    assert propose()["S001"]["AllocatedQty"] == 8


def test_an_empty_warehouse_still_shows_the_need(company: Company, propose: Propose) -> None:
    company.store("S001", sold=56, left=0)
    line = propose()["S001"]
    assert (line["NeededQty"], line["AllocatedQty"]) == (13, 0)


stores = st.lists(
    st.tuples(st.integers(0, 200), st.integers(0, 30), st.sampled_from([1, 2, 3, 6])), min_size=1, max_size=5
)


@settings(max_examples=20, deadline=None, suppress_health_check=[HealthCheck.function_scoped_fixture])
@given(stores=stores, warehouse=st.integers(0, 120))
def test_whatever_the_stores_need_the_warehouse_gives_only_what_it_has(
    db: Database, propose: Propose, stores: list[tuple[int, int, int]], warehouse: int
) -> None:
    db.clear()
    company = Company(db)
    company.item("1001")
    if warehouse:
        company.post("CENTRAL", warehouse, AS_OF)
    for number, (sold, left, pack) in enumerate(stores, start=1):
        if sold + left:
            company.store(f"S{number:03}", sold=sold, left=left, pack=pack)
    lines = propose().values()
    assert sum(line["AllocatedQty"] for line in lines) <= warehouse
    for line in lines:
        assert 0 <= line["AllocatedQty"] <= line["NeededQty"]
        assert line["AllocatedQty"] % line["PackSize"] == 0
        # Enough packs to reach the target, and not one more.
        missing = line["TargetQty"] - line["OnHandQty"] + line["PromisedQty"] - line["IncomingQty"]
        assert line["NeededQty"] - line["PackSize"] < missing <= line["NeededQty"]


def test_calculating_a_day_again_cancels_the_draft(company: Company, db: Database, propose: Propose) -> None:
    company.store("S001", sold=56, left=0)
    propose()
    propose()
    propose(AS_OF - DAY)
    proposals = db.rows("SELECT AsOfDate, Status FROM repl.Proposal ORDER BY ProposalId")
    assert [row["Status"] for row in proposals] == ["Cancelled", "Draft", "Draft"]


def test_a_failed_calculation_leaves_everything_as_it_was(company: Company, db: Database, propose: Propose) -> None:
    company.store("S001", sold=56, left=0)
    propose()
    company.sku("S002", safety=10_001)
    with pytest.raises(pymssql.Error, match="more packs than"):
        propose()
    assert db.rows("SELECT Status FROM repl.Proposal") == [{"Status": "Draft"}]


@pytest.mark.parametrize(
    "days", [{"HistoryDays": 6}, {"HistoryDays": 366}, {"LeadTimeDays": -1}, {"ReviewDays": 0}, {"SafetyDays": 61}]
)
def test_days_out_of_range_are_refused(company: Company, propose: Propose, days: dict[str, int]) -> None:
    with pytest.raises(pymssql.Error, match="Days out of range"):
        propose(**days)


def test_the_day_is_required(db: Database) -> None:
    with pytest.raises(pymssql.Error, match="Give the day"):
        db.run("EXEC repl.CreateProposal @AsOfDate = NULL")


def test_two_calculations_do_not_run_at_once(company: Company, second_connection: Database, propose: Propose) -> None:
    second_connection.run("BEGIN TRANSACTION")
    second_connection.run(
        "EXEC sp_getapplock @Resource = N'repl.CreateProposal', @LockMode = 'Exclusive', @LockOwner = 'Transaction'"
    )
    with pytest.raises(pymssql.Error, match="Another proposal is being calculated"):
        propose()
    second_connection.run("ROLLBACK TRANSACTION")
    assert propose() == {}
