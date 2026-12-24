"""Stock counts: what an app may send, what comes out of it, and what happens when goods or messages are late."""

from __future__ import annotations

import datetime as dt
import json
import threading
import uuid

import pymssql
import pytest
from conftest import Company, Database, Row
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


# Scans that are sent twice, late or badly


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


quantities = st.lists(st.tuples(st.sampled_from(["1001", "1002"]), st.integers(0, 50)), max_size=6)


# Starting and listing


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
