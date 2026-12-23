"""Deadlocks between two postings, and what is left of them for the administrator."""

from __future__ import annotations

import datetime as dt
import threading
import time

import pymssql
import pytest
from conftest import Company, Database, Row

ITEMS = ("1001", "1002")


def post_in_order(company: Company, items: tuple[str, ...], barrier: threading.Barrier, lost: list[str]) -> None:
    """One transaction that posts a receipt of each item in turn, the way two people post at the same time."""
    company.db.run("BEGIN TRANSACTION")
    try:
        for item in items:
            company.post("CENTRAL", 1, dt.date(2026, 6, 1), item=item)
            if item == items[0]:
                barrier.wait(timeout=30)
        company.db.run("COMMIT TRANSACTION")
    except pymssql.Error as error:
        lost.append(str(error))


def test_postings_in_opposite_order_deadlock_on_the_totals(
    db: Database, admin: Database, second_connection: Database
) -> None:
    for database in (db, second_connection):
        database.run("SET LOCK_TIMEOUT 30000")
    started = admin.value("SELECT SYSUTCDATETIME()")
    first, second = Company(db), Company(second_connection)
    second.entry_no = 100
    for company in (first, second):
        company.insert("Item", {"No_": f"warm-up {company.entry_no}"})  # reads the field lists before the race
        company.post("S001", 1, dt.date(2026, 6, 1), item=f"warm-up {company.entry_no}")

    barrier, lost = threading.Barrier(2), list[str]()
    threads = [
        threading.Thread(target=post_in_order, args=(first, ITEMS, barrier, lost)),
        threading.Thread(target=post_in_order, args=(second, ITEMS[::-1], barrier, lost)),
    ]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(timeout=60)
    assert len(lost) == 1
    assert "deadlock victim" in lost[0]

    rows = report(admin, started)
    assert [row["Outcome"] for row in rows] == ["lost", "won"]
    # They posted different entries. What they fought over is the running total of each item.
    assert {row["IndexName"] for row in rows} == {"VSIFTIDX"}
    assert all("$VSIFT$" in row["ObjectName"] for row in rows)
    assert all("Ledger Entry" in row["Statement"] or "Value Entry" in row["Statement"] for row in rows)


def report(admin: Database, since: dt.datetime) -> list[Row]:
    """The events reach the file a few seconds after the deadlock."""
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        if rows := admin.rows("EXEC dbo.DeadlockReport @Since = %s", since.isoformat(timespec="milliseconds")):
            return rows
        time.sleep(0.5)
    pytest.fail("The deadlock was not recorded.")
