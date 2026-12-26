"""Stands in for BAS, which is not here: keeps what it is sent in a small database of its own, and answers.

It is as strict as BAS would be about two things. What it has taken from a message is there as a whole or not at all,
and nothing changes in a period that the accountants have closed.
"""

from __future__ import annotations

import sqlite3
from pathlib import Path
from typing import NamedTuple, Self

from lxml import etree
from message import Head, canonical, documents, parse, write

TABLES = """
CREATE TABLE IF NOT EXISTS exchange (last_sent INTEGER, confirmed INTEGER, last_taken INTEGER);
CREATE TABLE IF NOT EXISTS document (kind TEXT, key TEXT, day TEXT, content TEXT, PRIMARY KEY (kind, key));
CREATE TABLE IF NOT EXISTS refusal
    (kind TEXT, key TEXT, sent_in INTEGER, reason TEXT, first_told_in INTEGER, PRIMARY KEY (kind, key));
INSERT INTO exchange SELECT 0, 0, 0 WHERE NOT EXISTS (SELECT 1 FROM exchange);
"""


class State(NamedTuple):
    last_sent: int
    confirmed: int
    last_taken: int


class StandIn:
    def __init__(self, file: Path, closed_until: str = "") -> None:
        self.closed_until = closed_until  # such as 2026-10-31
        self.database = sqlite3.connect(file)
        self.database.executescript(TABLES)

    def __enter__(self) -> Self:
        return self

    def __exit__(self, *_: object) -> None:
        self.database.close()

    @property
    def state(self) -> State:
        return State(*self.database.execute("SELECT last_sent, confirmed, last_taken FROM exchange").fetchone())

    def take(self, text: str) -> str:
        """Stores a message from Navision, and says what became of it."""
        head, body = parse(text, sender="NAV")
        with self.database:
            state = self.state
            if head.taken_no > state.last_sent:
                # Navision knows messages of ours that we do not: we are an older copy. Go on after them.
                self.database.execute("UPDATE exchange SET last_sent = ?", (head.taken_no,))
            if head.no <= state.last_taken:
                return f"message {head.no} is an old one"
            if head.confirmed_no > state.last_taken:
                return f"message {head.no} has to wait: BAS had taken {head.confirmed_no} once, and has gone back"
            refused = self.store(head, body)
            self.database.execute("DELETE FROM refusal WHERE first_told_in <= ?", (head.taken_no,))
            self.database.execute("UPDATE exchange SET confirmed = ?, last_taken = ?", (head.taken_no, head.no))
        return f"took message {head.no}: {len(body) - refused} documents, {refused} refused"

    def store(self, head: Head, body: list[etree._Element]) -> int:
        refused = 0
        known = {(kind, key): content for kind, key, content in self.documents()}
        sent = {(kind, key): (day, content) for kind, key, day, content in documents(body)}
        if head.everything:
            gone = [(*name, self.closed_until) for name in known.keys() - sent.keys()]
            # A store or a vendor has no day.
            self.database.executemany("DELETE FROM document WHERE kind = ? AND key = ? AND (day = '' OR day > ?)", gone)
        for (kind, key), (day, content) in sent.items():
            self.database.execute("DELETE FROM refusal WHERE kind = ? AND key = ?", (kind, key))
            if (kind, key) in known and canonical(known[kind, key]) == canonical(content):
                continue
            if day and day <= self.closed_until:
                refused += 1
                self.database.execute(
                    "INSERT INTO refusal VALUES (?, ?, ?, ?, NULL)",
                    (kind, key, head.no, f"Період закрито до {self.closed_until}"),
                )
                continue
            self.database.execute("INSERT OR REPLACE INTO document VALUES (?, ?, ?, ?)", (kind, key, day, content))
        return refused

    def make(self) -> str:
        """The next message to Navision. It names every refusal that Navision has not heard of for sure."""
        with self.database:
            self.database.execute("UPDATE exchange SET last_sent = last_sent + 1")
            state = self.state
            self.database.execute(
                "UPDATE refusal SET first_told_in = ? WHERE first_told_in IS NULL", (state.last_sent,)
            )
        body = [
            etree.Element("Refused", Kind=kind, Key=key, SentIn=str(sent_in), Reason=reason)
            for kind, key, sent_in, reason in self.database.execute(
                "SELECT kind, key, sent_in, reason FROM refusal ORDER BY kind, key"
            )
        ]
        return write(Head("BAS", "NAV", state.last_sent, state.last_taken, state.confirmed), body)

    def documents(self) -> list[tuple[str, str, str]]:
        return self.database.execute("SELECT kind, key, content FROM document ORDER BY kind, key").fetchall()
