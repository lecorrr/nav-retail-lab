"""Stock counts: what an app may send, what comes out of it, and what happens when goods or messages are late."""

from __future__ import annotations

import datetime as dt
import json
import threading
import uuid
from collections.abc import Iterator
from decimal import Decimal
from typing import Any

import pymssql
import pytest
from conftest import COMPANY_DB, Company, Database, Row
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st

DAY = dt.date(2026, 6, 1)


class Count:
    """A count in store S001, and the app that scans in it. The app knows what the server told it last."""

    def __init__(self, db: Database, company: Company, no: int) -> None:
        self.db = db
        self.company = company
        self.no = no
        self.listen()

    def listen(self) -> Row:
        """Asks the server for news, as the app does every few seconds."""
        [state] = self.db.rows("EXEC cnt.GetState %d", self.no)
        self.knows = {"ledgerEntryNo": state["LedgerEntryNo"], "recountNo": state["RecountNo"]}
        return state

    def make(self, item: object = "1001", quantity: object = 1, **fields: object) -> dict[str, object]:
        """A scan as the app writes it. It is not sent yet."""
        return {
            "scanId": str(uuid.uuid4()),
            "itemNo": item,
            "variantCode": "",
            "quantity": quantity,
            "shelf": "A1",
            "countedBy": "Олена",
            "scannedAt": "2026-06-01T18:02:11Z",
            **self.knows,
            **fields,
        }

    def send(self, *scans: object) -> list[str]:
        """Sends scans and returns what became of each."""
        answers = self.db.rows("EXEC cnt.RecordScans %d, %s", self.no, json.dumps(scans, ensure_ascii=False))
        return [answer["Outcome"] for answer in answers]

    def scan(self, item: str = "1001", quantity: int = 1) -> None:
        assert self.send(self.make(item, quantity)) == ["stored"]

    def recount(self, item: str = "1001") -> None:
        self.db.run("EXEC cnt.RecountItem %d, %s, N'', N'Ірина'", self.no, item)

    def differences(self) -> dict[str, tuple[Any, ...]]:
        """What the supervisor sees: books, counted, difference and state, by item."""
        return {
            row["ItemNo"]: (row["BookQty"], row["CountedQty"], row["DifferenceQty"], row["State"])
            for row in self.db.rows("EXEC cnt.ListDifferences %d", self.no)
        }

    def close(self, *, not_counted_is_zero: bool = False) -> None:
        self.db.run("EXEC cnt.CloseCount %d, N'Ірина', %d", self.no, int(not_counted_is_zero))

    def result(self) -> dict[str, tuple[Any, ...]]:
        lines = self.db.rows("SELECT * FROM cnt.StockCountLine WHERE StockCountId = %d", self.no)
        return {line["ItemNo"]: (line["BookQty"], line["CountedQty"]) for line in lines}


@pytest.fixture
def store(company: Company) -> Company:
    """Two stores and two items. S001 has 10 of the first."""
    company.location("S001")
    company.location("S002")
    company.item("1002")
    company.post("S001", 10, DAY)
    return company


@pytest.fixture
def count(store: Company, db: Database) -> Count:
    return Count(db, store, db.value("EXEC cnt.StartCount N'S001', N'Ірина'"))


def test_a_count_that_matches_the_books_has_no_differences(count: Count) -> None:
    count.scan(quantity=4)
    count.scan(quantity=6)
    assert count.differences() == {}
    count.close()
    assert count.result() == {"1001": (10, 10)}


def test_missing_and_surplus_goods_are_found(count: Count) -> None:
    count.scan("1001", 7)
    count.scan("1002", 2)
    assert count.differences() == {"1001": (10, 7, -3, "counted"), "1002": (0, 2, 2, "counted")}


def test_the_dearest_difference_comes_first(count: Count, db: Database) -> None:
    db.run("UPDATE nav.[Item] SET [Unit Cost] = CASE [No_] WHEN N'1001' THEN 5 ELSE 100 END")
    count.scan("1001", 7)
    count.scan("1002", 1)
    rows = db.rows("EXEC cnt.ListDifferences %d", count.no)
    assert [(row["ItemNo"], row["DifferenceCost"]) for row in rows] == [("1002", 100), ("1001", -15)]


def test_only_the_store_that_is_counted_matters(count: Count) -> None:
    count.company.post("S002", 50, DAY)
    count.scan(quantity=10)
    assert count.differences() == {}


def test_a_mistake_is_taken_back_with_a_negative_quantity(count: Count) -> None:
    count.scan(quantity=12)
    count.scan(quantity=-2)
    assert count.differences() == {}


# Scans that are sent twice, late or badly


def test_a_scan_sent_twice_is_stored_once(count: Count) -> None:
    scan = count.make(quantity=10)
    assert count.send(scan) == ["stored"]
    assert count.send(scan, scan) == ["stored", "stored"]
    assert count.differences() == {}


def send_at_once(parcels: list[tuple[int, list[list[dict[str, object]]]]]) -> list[pymssql.Error]:
    """Every parcel is an app with a connection of its own: a count, and the batches for it. Returns what failed."""
    start = threading.Barrier(len(parcels))
    failures: list[pymssql.Error] = []

    def send(count: int, batches: list[list[dict[str, object]]]) -> None:
        connection = Database()
        try:
            start.wait()
            for batch in batches:
                connection.rows("EXEC cnt.RecordScans %d, %s", count, json.dumps(batch))
        except pymssql.Error as failure:
            failures.append(failure)
        finally:
            connection.close()

    threads = [threading.Thread(target=send, args=parcel) for parcel in parcels]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    return failures


def test_the_same_scans_sent_from_several_connections_at_once_are_stored_once(count: Count, db: Database) -> None:
    scans = [count.make() for _ in range(200)]
    assert send_at_once([(count.no, [scans] * 5)] * 4) == []
    assert db.value("SELECT COUNT(*) FROM cnt.Scan") == 200


def test_everybody_can_send_at_once_as_after_an_outage(count: Count, db: Database) -> None:
    other = db.value("EXEC cnt.StartCount N'S002', N'Тарас'")
    parcels = [(no, [[count.make() for _ in range(200)] for _ in range(10)]) for no in [count.no, other] * 4]
    assert send_at_once(parcels) == []
    assert db.value("SELECT COUNT(*) FROM cnt.Scan") == 8 * 10 * 200


@pytest.mark.parametrize(
    ("fields", "outcome"),
    [
        ({"itemNo": "9999"}, "unknown item"),
        ({"itemNo": None}, "incomplete"),
        ({"scanId": "not an id"}, "incomplete"),
        ({"scanId": None}, "incomplete"),
        ({"quantity": 10_000}, "quantity"),
        ({"quantity": -10_000}, "quantity"),
        ({"quantity": 1.5}, "incomplete"),
        ({"quantity": ""}, "incomplete"),
        ({"quantity": 10**12}, "incomplete"),
        ({"countedBy": ""}, "incomplete"),
        ({"countedBy": "О" * 51}, "incomplete"),
        ({"shelf": "9" * 21}, "incomplete"),
        ({"shelf": "9" * 500}, "incomplete"),
        ({"scannedAt": "yesterday"}, "incomplete"),
        ({"scannedAt": ""}, "incomplete"),
        ({"ledgerEntryNo": None}, "incomplete"),
        ({"recountNo": -1}, "incomplete"),
    ],
)
def test_a_bad_scan_is_refused_and_does_not_hold_up_the_others(
    count: Count, db: Database, fields: dict[str, object], outcome: str
) -> None:
    good = count.make(quantity=10)
    assert count.send(count.make(**fields), good) == [outcome, "stored"]
    [stored] = db.rows("SELECT ScanId, CountedBy, Shelf, ScannedAt FROM cnt.Scan")
    assert (str(stored["ScanId"]), stored["CountedBy"], stored["Shelf"]) == (good["scanId"], "Олена", "A1")
    assert stored["ScannedAt"] == dt.datetime(2026, 6, 1, 18, 2, 11)


def test_a_bad_scan_does_not_stand_in_for_a_good_one_with_the_same_id(count: Count, db: Database) -> None:
    good = count.make(quantity=10)
    assert count.send(good | {"countedBy": ""}, good, good) == ["incomplete", "stored", "stored"]
    assert db.value("SELECT COUNT(*) FROM cnt.Scan") == 1


def test_whatever_stands_where_a_scan_should_be_gets_an_answer(count: Count) -> None:
    assert count.send(1, "scan", None, [], {}, count.make()) == ["incomplete"] * 5 + ["stored"]


@pytest.mark.parametrize("scans", ["", "scans", '{"scanId": 1}', None])
def test_scans_have_to_be_a_json_array(count: Count, db: Database, scans: str | None) -> None:
    with pytest.raises(pymssql.Error, match="have to be a JSON array"):
        db.run("EXEC cnt.RecordScans %d, %s", count.no, scans)


def test_an_empty_shelf_is_a_result_too(count: Count) -> None:
    count.scan(quantity=0)
    assert count.differences() == {"1001": (10, 0, -10, "counted")}
    count.close()
    assert count.result() == {"1001": (10, 0)}


# Goods that move while people count


def test_goods_booked_before_the_app_last_heard_from_the_server_are_in_the_books(count: Count) -> None:
    count.company.post("S001", 5, DAY)
    count.listen()
    count.scan(quantity=15)
    assert count.differences() == {}


def test_an_item_that_moved_after_its_scan_has_to_be_counted_again(count: Count) -> None:
    count.scan(quantity=10)
    count.company.post("S001", -1, DAY)
    assert count.differences() == {"1001": (10, 10, 0, "moved")}
    with pytest.raises(pymssql.Error, match="Count them again: 1001"):
        count.close()
    assert count.listen()["Status"] == "Open"
    count.recount()
    count.listen()
    count.scan(quantity=9)
    count.close()
    assert count.result() == {"1001": (9, 9)}


def test_a_scan_that_arrives_late_does_not_hide_that_the_goods_moved(count: Count) -> None:
    made_offline = count.make(quantity=10)
    count.company.post("S001", -1, DAY)
    assert count.send(made_offline) == ["stored"]
    assert count.differences() == {"1001": (10, 10, 0, "moved")}


def test_goods_that_move_in_and_out_again_count_as_moved(count: Count) -> None:
    count.scan(quantity=10)
    count.company.post("S001", -1, DAY)
    count.company.post("S001", 1, DAY, entry_type=1)
    assert count.differences() == {"1001": (10, 10, 0, "moved")}


def test_trade_in_other_items_and_stores_changes_nothing(count: Count) -> None:
    count.scan(quantity=10)
    count.company.post("S002", 5, DAY)
    count.company.post("S001", 5, DAY, item="1002")
    assert count.differences() == {"1002": (5, None, None, "not counted")}


def test_an_app_that_knows_more_than_the_server_is_not_believed(count: Count) -> None:
    # As after the database was restored to an earlier moment.
    assert count.send(count.make(quantity=10, ledgerEntryNo=10**6, recountNo=10**6)) == ["stored"]
    count.company.post("S001", -1, DAY)
    assert count.differences() == {"1001": (10, 10, 0, "moved")}
    count.recount()
    assert count.differences() == {"1001": (9, None, None, "not counted")}


# Counting again


def test_a_recount_replaces_the_earlier_scans(count: Count, db: Database) -> None:
    count.scan(quantity=3)
    count.recount()
    state = count.listen()
    asked = {"ItemNo": "1001", "VariantCode": "", "Description": "Item 1001", "RecountNo": state["RecountNo"]}
    assert db.rows("EXEC cnt.ListRecounts %d", count.no) == [asked | {"IsWaiting": True}]
    count.scan(quantity=10)
    assert db.rows("EXEC cnt.ListRecounts %d", count.no) == [asked | {"IsWaiting": False}]
    assert count.differences() == {}
    assert db.value("SELECT COUNT(*) FROM cnt.Scan") == 2


def test_a_scan_from_before_the_recount_does_not_count_however_late_it_comes(count: Count) -> None:
    made_offline = count.make(quantity=10)
    count.recount()
    count.listen()
    count.scan(quantity=10)
    assert count.send(made_offline) == ["stored"]
    assert count.differences() == {}


def test_a_recount_of_one_item_leaves_the_others_alone(count: Count) -> None:
    count.scan("1001", 10)
    count.scan("1002", 1)
    count.recount("1002")
    assert count.differences() == {}


def test_recounts_are_asked_for_one_after_the_other(count: Count, second_connection: Database) -> None:
    """An app asks for what is newer than the last one it heard of, so a lower number must not appear after a higher."""
    second_connection.run("BEGIN TRANSACTION")
    second_connection.run("EXEC cnt.RecountItem %d, N'1001', N'', N'Ірина'", count.no)
    count.db.run("SET LOCK_TIMEOUT 200")
    with pytest.raises(pymssql.Error, match="Lock request time out"):
        count.recount("1002")


def test_only_known_items_are_counted_again(count: Count) -> None:
    with pytest.raises(pymssql.Error, match="no such item"):
        count.recount("9999")


# Closing


def test_what_nobody_scanned_stops_the_closing_unless_it_is_taken_for_gone(count: Count) -> None:
    count.scan("1002", 1)
    assert count.differences() == {"1001": (10, None, None, "not counted"), "1002": (0, 1, 1, "counted")}
    with pytest.raises(pymssql.Error, match="nobody has scanned: 1"):
        count.close()
    assert count.result() == {}
    count.close(not_counted_is_zero=True)
    assert count.result() == {"1001": (10, 0), "1002": (0, 1)}
    assert count.differences() == {"1001": (10, 0, -10, "not counted"), "1002": (0, 1, 1, "counted")}


def test_less_than_nothing_cannot_be_counted(count: Count) -> None:
    count.scan(quantity=-1)
    with pytest.raises(pymssql.Error, match="More was taken back than was counted"):
        count.close()


def test_the_result_does_not_change_after_the_closing(count: Count) -> None:
    count.scan(quantity=8)
    count.close()
    count.company.post("S001", -8, DAY)
    assert count.differences() == {"1001": (10, 8, -2, "counted")}
    for change in (
        lambda: count.send(count.make()),
        count.recount,
        count.close,
        lambda: count.db.run("EXEC cnt.CancelCount %d, N'Ірина'", count.no),
    ):
        with pytest.raises(pymssql.Error, match="no such open count"):
            change()
    assert count.result() == {"1001": (10, 8)}


def test_closing_waits_for_scans_that_are_being_stored(count: Count, second_connection: Database) -> None:
    count.scan(quantity=9)
    second_connection.run("BEGIN TRANSACTION")
    second_connection.rows("EXEC cnt.RecordScans %d, %s", count.no, json.dumps([count.make()]))
    count.db.run("SET LOCK_TIMEOUT 200")
    with pytest.raises(pymssql.Error, match="Lock request time out"):
        count.close()
    second_connection.run("COMMIT TRANSACTION")
    count.close()
    assert count.result() == {"1001": (10, 10)}


def test_the_differences_become_lines_for_the_physical_inventory_journal(count: Count, db: Database) -> None:
    db.run("UPDATE nav.[Item] SET [Unit Cost] = 12.5")
    count.company.item("1003")
    count.company.post("S001", 1, DAY, item="1003")
    count.listen()
    count.scan("1001", 7)
    count.scan("1002", 2)
    count.scan("1003", 1)
    with pytest.raises(pymssql.Error, match="Close the count first"):
        db.run("EXEC cnt.ListJournalLines %d", count.no)
    count.close()
    lines = db.rows("EXEC cnt.ListJournalLines %d", count.no)
    assert [
        (line["ItemNo"], line["EntryType"], line["Quantity"], line["QtyCalculated"], line["QtyPhysInventory"])
        for line in lines
    ] == [("1001", 3, 3, 10, 7), ("1002", 2, 2, 0, 2)]
    assert {(line["DocumentNo"], line["LocationCode"], line["UnitCost"]) for line in lines} == {
        (f"COUNT{count.no:06}", "S001", Decimal("12.5"))
    }


quantities = st.lists(st.tuples(st.sampled_from(["1001", "1002"]), st.integers(0, 50)), max_size=6)


@settings(max_examples=15, deadline=None, suppress_health_check=[HealthCheck.function_scoped_fixture])
@given(booked=quantities, found=quantities)
def test_after_the_adjustments_the_ledger_says_what_was_found(
    db: Database, booked: list[tuple[str, int]], found: list[tuple[str, int]]
) -> None:
    db.clear()
    company = Company(db)
    company.location("S001")
    for item in ("1001", "1002"):
        company.item(item)
    for item, quantity in booked:
        if quantity:
            company.post("S001", quantity, DAY, item=item)
    count = Count(db, company, db.value("EXEC cnt.StartCount N'S001', N'Ірина'"))
    for item, quantity in found:
        count.scan(item, quantity)
    count.close(not_counted_is_zero=True)
    for line in db.rows("EXEC cnt.ListJournalLines %d", count.no):
        sign = 1 if line["EntryType"] == 2 else -1
        company.post("S001", sign * int(line["Quantity"]), DAY, item=line["ItemNo"], entry_type=line["EntryType"])
    stock = db.rows(
        "SELECT [Item No_] AS item, SUM([Quantity]) AS quantity FROM nav.[Item Ledger Entry]"
        " GROUP BY [Item No_] HAVING SUM([Quantity]) <> 0"
    )
    expected: dict[str, int] = {}
    for item, quantity in found:
        expected[item] = expected.get(item, 0) + quantity
    assert {row["item"]: row["quantity"] for row in stock} == {item: left for item, left in expected.items() if left}


# Starting and listing


def test_a_place_has_one_open_count_at_a_time(count: Count, db: Database) -> None:
    with pytest.raises(pymssql.Error, match="being counted already"):
        db.run("EXEC cnt.StartCount N'S001', N'Ірина'")
    db.run("EXEC cnt.CancelCount %d, N'Ірина'", count.no)
    assert db.value("EXEC cnt.StartCount N'S001', N'Ірина'") > count.no


@pytest.mark.parametrize("place", ["S009", "TRANSIT", ""])
def test_only_real_places_are_counted(store: Company, db: Database, place: str) -> None:
    store.insert("Location", {"Code": "TRANSIT", "Use As In-Transit": 1})
    with pytest.raises(pymssql.Error, match="no such place"):
        db.run("EXEC cnt.StartCount %s, N'Ірина'", place)


def test_the_lists_show_what_is_open(count: Count, db: Database) -> None:
    [counted] = db.rows("EXEC cnt.ListOpenCounts")
    assert (counted["StockCountId"], counted["LocationName"], counted["StartedBy"]) == (
        count.no, "Location S001", "Ірина",
    )  # fmt: skip
    places = {row["LocationCode"]: row["OpenStockCountId"] for row in db.rows("EXEC cnt.ListLocations")}
    assert places == {"CENTRAL": 0, "S001": count.no, "S002": 0}


def test_the_app_gets_every_item_with_each_of_its_bar_codes(store: Company, db: Database) -> None:
    store.item("1003", blocked=True)
    store.insert("Item", {"No_": "DELIVERY", "Type": 1})
    for code, item, kind, discontinued in [
        ("2000001000014", "1001", 3, 0),
        ("2000001000021", "1001", 3, 0),
        ("2000001000038", "1002", 3, 1),
        ("VENDOR-77", "1002", 2, 0),
    ]:
        store.insert(
            "Item Cross Reference",
            {
                "Item No_": item,
                "Cross-Reference Type": kind,
                "Cross-Reference No_": code,
                "Discontinue Bar Code": discontinued,
            },
        )
    assert [(row["ItemNo"], row["BarCode"]) for row in db.rows("EXEC cnt.ListItems")] == [
        ("1001", "2000001000014"),
        ("1001", "2000001000021"),
        ("1002", ""),
        ("1003", ""),
    ]


@pytest.fixture
def counter(count: Count) -> Iterator[Count]:
    """The count as nav_counter sees it."""
    connection = Database(COMPANY_DB, "nav_counter")
    yield Count(connection, count.company, count.no)
    connection.close()


def test_a_counter_scans_and_does_not_see_the_books(counter: Count, count: Count) -> None:
    counter.scan(quantity=7)
    assert counter.db.value("EXEC cnt.GetRights") is False
    assert counter.db.rows("EXEC cnt.ListItems") != []
    for forbidden in (
        counter.differences,
        counter.close,
        counter.recount,
        lambda: counter.db.run("EXEC cnt.StartCount N'S002', N'Олена'"),
        lambda: counter.db.run("EXEC cnt.CancelCount %d, N'Олена'", count.no),
        lambda: counter.db.rows("SELECT * FROM cnt.CountResult(%d)", count.no),
        lambda: counter.db.rows("SELECT * FROM cnt.Scan"),
    ):
        with pytest.raises(pymssql.Error, match="permission was denied"):
            forbidden()


def test_a_supervisor_does_everything_in_a_count_and_reads_no_table(count: Count) -> None:
    supervisor = Count(Database(COMPANY_DB, "nav_supervisor"), count.company, count.no)
    assert supervisor.db.value("EXEC cnt.GetRights") is True
    supervisor.scan(quantity=7)
    supervisor.recount()
    supervisor.listen()
    supervisor.scan(quantity=10)
    assert supervisor.differences() == {}
    supervisor.close()
    for table in ("cnt.Scan", "nav.[Item]", "nav.[Item Ledger Entry]"):
        with pytest.raises(pymssql.Error, match="permission was denied"):
            supervisor.db.rows(f"SELECT TOP (1) 1 AS x FROM {table}")
    supervisor.db.close()
