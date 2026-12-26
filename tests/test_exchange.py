"""The messages between Navision and BAS: whatever happens to them, nothing is missing in the end or there twice."""

from __future__ import annotations

import datetime as dt
import shutil
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import Any, ClassVar

import drill
import exchange
import pymssql
import pytest
from conftest import COMPANY_DB, Company, Database, Row, at_once
from hypothesis import HealthCheck, settings
from hypothesis import strategies as st
from hypothesis.stateful import RuleBasedStateMachine, precondition, rule, run_state_machine_as_test
from lxml import etree
from made_up_books import Books
from made_up_shop import DAY, JUNE_1
from message import NotAMessage, canonical, documents, parse
from stand_in import StandIn

type OpenBas = Callable[..., StandIn]


class TalkingBooks(Books):
    """Navision's side of the exchange."""

    def speak(self, up_to: dt.date | None = None) -> str:
        [message] = self.db.rows("EXEC bas.MakeMessage %s", up_to)
        parse(message["Message"], sender="NAV")
        return str(message["Message"])

    def hear(self, text: str) -> Row:
        parse(text, sender="BAS")
        return self.db.rows("EXEC bas.TakeMessage %s", text)[0]

    def restore(self, exchange: list[Row], documents: list[Row]) -> None:
        """The memory of the exchange as it was, with the mark that SQL Server leaves when it restores a database."""
        for table, rows in {"bas.Exchange": exchange, "bas.Document": documents}.items():
            self.db.run(f"DELETE FROM {table}")
            for row in rows:
                names = ", ".join(row)
                self.db.run(f"INSERT INTO {table} ({names}) VALUES ({', '.join(['%s'] * len(row))})", *row.values())
        self.db.run("UPDATE bas.Exchange SET RecoveryFork = NEWID()")

    def memory(self) -> tuple[list[Row], list[Row]]:
        rows = self.db.rows("SELECT * FROM bas.Exchange")
        for row in rows:  # pymssql takes no UUID back
            row["RecoveryFork"] = row["RecoveryFork"] and str(row["RecoveryFork"])
        return rows, self.db.rows("SELECT * FROM bas.Document")


@pytest.fixture
def books(company: Company, db: Database) -> TalkingBooks:
    return TalkingBooks(company, db)


@pytest.fixture
def open_bas(tmp_path: Path) -> Iterator[OpenBas]:
    """Opens a stand-in on a file, and closes them all in the end."""
    opened: list[StandIn] = []

    def run(name: str = "bas.sqlite", closed_until: str = "") -> StandIn:
        opened.append(StandIn(tmp_path / name, closed_until))
        return opened[-1]

    yield run
    for bas in opened:
        bas.database.close()


@pytest.fixture
def bas(open_bas: OpenBas) -> StandIn:
    return open_bas()


def sent(text: str) -> set[tuple[str, str]]:
    """The documents in a message, by kind and key."""
    return {(kind, key) for kind, key, _, _ in documents(parse(text, sender="NAV")[1])}


def settle(books: TalkingBooks, bas: StandIn, most: int = 4) -> None:
    """Both talk without trouble until Navision has nothing left to say. Then BAS has to have what Navision has."""
    for _ in range(most):
        bas.take(books.speak())
        books.hear(bas.make())
        if all(row["State"] == "BAS has it" for row in books.documents().values()):
            break
    here = {name: canonical(row["Content"]) for name, row in books.documents().items()}
    assert {(kind, key): canonical(content) for kind, key, content in bas.documents()} == here


def test_what_bas_has_is_not_sent_again(books: TalkingBooks, bas: StandIn) -> None:
    books.next_day(120, 240)
    message = etree.fromstring(text := books.speak())
    assert dict(message.attrib) == {
        "From": "NAV",
        "To": "BAS",
        "No": "1",
        "TakenNo": "0",
        "ConfirmedNo": "0",
        "Everything": "true",
    }
    assert sent(text) == set(books.documents())
    settle(books, bas)
    assert sent(books.speak()) == set()
    books.adjust_cost(books.sales[0], -2)
    assert sent(books.speak()) == {("RetailSales", "S001 2026-06-01")}
    settle(books, bas)


def test_two_exchanges_at_once_take_turns(books: TalkingBooks) -> None:
    for _ in range(3):
        books.next_day(120, 60)
    assert at_once([lambda connection: connection.run("EXEC bas.MakeMessage")] * 4) == []
    assert books.db.value("SELECT LastSentNo FROM bas.Exchange") == 4
    assert {row["State"] for row in books.documents().values()} == {"sent"}


def test_later_days_can_be_kept_back(books: TalkingBooks, bas: StandIn) -> None:
    for _ in range(3):
        books.next_day(120)
    days = {key for kind, key in sent(books.speak(JUNE_1 + DAY)) if kind == "RetailSales"}
    assert days == {"S001 2026-06-01", "S001 2026-06-02"}
    # What was sent once is in every message until BAS has it.
    assert {key for kind, key in sent(books.speak(JUNE_1)) if kind == "RetailSales"} == days
    settle(books, bas)


def test_a_lost_message_is_made_up_for_and_a_repeated_one_changes_nothing(books: TalkingBooks, bas: StandIn) -> None:
    books.next_day(120)
    books.speak()  # lost
    books.next_day(60)
    second = books.speak()
    assert ("RetailSales", "S001 2026-06-01") in sent(second)
    bas.take(second)
    assert bas.take(second) == "message 2 is an old one"
    answer = bas.make()
    assert books.hear(answer)["Confirmed"] == len(sent(second))
    assert books.hear(answer)["Outcome"] == "has had this message of BAS before"
    assert sent(books.speak()) == set()


def test_bas_refuses_what_belongs_to_a_closed_period(books: TalkingBooks, open_bas: OpenBas) -> None:
    books.next_day(120)
    books.next_day(60)
    strict = open_bas(closed_until="2026-06-01")
    strict.take(books.speak())
    strict.make()  # lost: BAS says it again
    result = books.hear(strict.make())
    assert (result["Refused"], books.documents()["RetailSales", "S001 2026-06-01"]["RefusedBecause"]) == (
        1,
        "Період закрито до 2026-06-01",
    )
    # It is not sent again by itself.
    assert sent(books.speak()) == set()
    strict.closed_until = ""
    books.db.run("EXEC bas.SendRefusedAgain")
    settle(books, strict)


def test_a_refusal_of_something_that_has_changed_since_does_not_count(books: TalkingBooks, open_bas: OpenBas) -> None:
    books.next_day(120)
    strict = open_bas(closed_until="2026-06-01")
    strict.take(books.speak())
    answer = strict.make()
    books.adjust_cost(books.sales[0], -2)
    changed = books.speak()
    result = books.hear(answer)
    assert result["Refused"] == 0
    assert books.documents()["RetailSales", "S001 2026-06-01"]["State"] == "sent"
    strict.closed_until = ""
    strict.take(changed)
    books.hear(strict.make())
    settle(books, strict)


def test_a_refused_document_that_has_changed_goes_out_again(books: TalkingBooks, open_bas: OpenBas) -> None:
    books.next_day(120)
    strict = open_bas(closed_until="2026-06-01")
    strict.take(books.speak())
    books.hear(strict.make())
    assert books.documents()["RetailSales", "S001 2026-06-01"]["State"] == "refused"
    books.adjust_cost(books.sales[0], -2)
    strict.closed_until = ""
    settle(books, strict)


def test_an_old_answer_does_not_confirm_what_is_sent_once_more(books: TalkingBooks, open_bas: OpenBas) -> None:
    books.next_day(120)
    strict = open_bas(closed_until="2026-06-01")
    strict.take(books.speak())
    books.hear(strict.make())
    strict.take(books.speak())  # now BAS knows that its refusal was heard, and says no more about it
    old_answer = strict.make()
    books.db.run("EXEC bas.SendRefusedAgain")
    assert ("RetailSales", "S001 2026-06-01") in sent(books.speak())  # lost
    books.hear(old_answer)
    assert books.documents()["RetailSales", "S001 2026-06-01"]["State"] == "sent"
    strict.closed_until = ""
    settle(books, strict)


def test_what_bas_has_refused_and_forgotten_goes_out_again(
    books: TalkingBooks, open_bas: OpenBas, tmp_path: Path
) -> None:
    books.next_day(120)
    settle(books, open_bas())
    shutil.copy(tmp_path / "bas.sqlite", tmp_path / "copy.sqlite")
    books.next_day(60)
    strict = open_bas(closed_until="2026-06-02")
    strict.take(books.speak())
    books.hear(strict.make())
    assert books.documents()["RetailSales", "S001 2026-06-02"]["State"] == "refused"
    # In the copy the month is still open.
    restored = open_bas("copy.sqlite")
    restored.take(books.speak())
    books.hear(restored.make())
    settle(books, restored)


def test_bas_gets_back_what_it_has_forgotten(books: TalkingBooks, open_bas: OpenBas, tmp_path: Path) -> None:
    books.next_day(120)
    settle(books, open_bas())
    shutil.copy(tmp_path / "bas.sqlite", tmp_path / "copy.sqlite")
    books.next_day(60)
    settle(books, open_bas())
    restored = open_bas("copy.sqlite")
    # Its own numbers have gone back too, so Navision does not listen to it until it has heard a message.
    assert books.hear(restored.make())["Outcome"] == "has had this message of BAS before"
    assert "has gone back" in restored.take(books.speak())
    result = books.hear(restored.make())
    assert (result["Outcome"], result["Forgotten"]) == ("took a message of BAS, which has gone back", 1)
    settle(books, restored)


def test_an_empty_bas_gets_everything(books: TalkingBooks, bas: StandIn, open_bas: OpenBas) -> None:
    books.next_day(120)
    settle(books, bas)
    settle(books, open_bas("new.sqlite"))


def test_a_restored_navision_makes_bas_forget_what_never_was(books: TalkingBooks, bas: StandIn) -> None:
    books.next_day(120)
    settle(books, bas)
    memory = books.memory()
    books.next_day(60, 90)
    settle(books, bas)
    # The second day is gone, as if the database came from a backup of the first evening.
    for table in ("vat.InvoiceLine", "vat.Invoice"):
        books.db.run(f"DELETE FROM {table} WHERE InvoiceId = (SELECT MAX(InvoiceId) FROM vat.Invoice)")
    books.restore(*memory)
    message = etree.fromstring(text := books.speak())
    assert (message.get("Everything"), int(message.get("No")) > 200_000_000_000) == ("true", True)
    assert ("RetailSales", "S001 2026-06-02") not in sent(text)
    settle(books, bas)
    assert ("RetailSales", "S001 2026-06-02") not in {(kind, key) for kind, key, _ in bas.documents()}


@pytest.mark.parametrize("sent_since", [0, 5])
def test_navision_can_tell_from_what_bas_says_that_it_has_gone_back(
    books: TalkingBooks, bas: StandIn, sent_since: int
) -> None:
    """As after going back to a snapshot of the whole machine, which SQL Server does not notice."""
    books.next_day(120)
    settle(books, bas)
    exchange_then, documents_then = books.memory()
    books.next_day(60)
    settle(books, bas)
    bas.take(books.speak())
    books.restore(exchange_then, documents_then)
    books.db.run("UPDATE bas.Exchange SET RecoveryFork = %s", exchange_then[0]["RecoveryFork"])
    for _ in range(sent_since):  # so many that the numbers alone say nothing
        books.speak()
    assert books.hear(bas.make())["Outcome"] == "has gone back, as BAS can tell. It gets everything again"
    settle(books, bas)


@pytest.mark.parametrize(
    "text",
    [
        "<Message",
        '<Message From="NAV" To="BAS" No="1" TakenNo="0" ConfirmedNo="0"/>',
        '<Message From="BAS" To="NAV" No="1" TakenNo="0"/>',
        '<Message From="BAS" To="NAV" No="first" TakenNo="0" ConfirmedNo="0"/>',
        '<Letter From="BAS" To="NAV" No="1" TakenNo="0" ConfirmedNo="0"/>',
    ],
)
def test_what_is_not_a_message_of_bas_is_not_taken(books: TalkingBooks, text: str) -> None:
    with pytest.raises(NotAMessage):
        parse(text, sender="BAS")
    with pytest.raises(pymssql.Error):
        books.db.rows("EXEC bas.TakeMessage %s", text)


def test_the_exchange_has_to_know_when_the_books_begin(db: Database) -> None:
    with pytest.raises(pymssql.Error, match="on which day the books in BAS begin"):
        db.rows("EXEC bas.MakeMessage")


@pytest.fixture
def in_the_test_database(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("NAVLAB_DATABASE", COMPANY_DB)


@pytest.mark.usefixtures("in_the_test_database")
def test_the_program_talks_until_everything_is_said(
    books: TalkingBooks, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    books.next_day(120)
    books.next_day(60)
    call = ["--stand-in", f"--folder={tmp_path}"]
    assert exchange.main([*call, "--closed-until=2026-06-01"]) == 0
    printed = capsys.readouterr().out
    assert "took message 1: 5 documents, 1 refused" in printed
    assert "RetailSales S001 2026-06-01: Період закрито до 2026-06-01" in printed
    assert exchange.main([*call, "--again"]) == 0
    assert "RetailSales    BAS has it         2" in capsys.readouterr().out
    # The same files are still there. Reading them again does no harm.
    assert exchange.main(call) == 0
    assert "sent 0 documents" in capsys.readouterr().out


@pytest.mark.usefixtures("in_the_test_database")
def test_the_program_finds_out_that_somebody_has_changed_bas(
    books: TalkingBooks, open_bas: OpenBas, tmp_path: Path, capsys: pytest.CaptureFixture[str]
) -> None:
    books.next_day(120)
    call = ["--stand-in", f"--folder={tmp_path}"]
    assert exchange.main(call) == 0
    with open_bas().database as database:
        database.execute("DELETE FROM document WHERE kind = 'Vendor'")
        database.execute("INSERT INTO document VALUES ('Vendor', 'V2', '', '<Vendor/>')")
    assert exchange.main(call) == 1
    assert "2 documents differ between Navision and BAS." in capsys.readouterr().err
    assert exchange.main([*call, "--everything"]) == 0


@pytest.mark.usefixtures("in_the_test_database")
def test_without_the_stand_in_the_message_waits_in_the_folder(books: TalkingBooks, tmp_path: Path) -> None:
    books.next_day(120)
    assert exchange.main([f"--folder={tmp_path}"]) == 0
    head, body = parse((tmp_path / exchange.TO_BAS).read_text(encoding="utf-8"), sender="NAV")
    assert (head.no, len(body)) == (1, 5)


@pytest.mark.usefixtures("in_the_test_database")
@pytest.mark.parametrize("seed", range(5))
def test_after_a_month_over_a_bad_line_both_sides_agree(
    books: TalkingBooks, seed: int, capsys: pytest.CaptureFixture[str]
) -> None:
    for number in range(12):
        books.next_day(120 + number, 60)
        books.receive_goods(cost=number + 1)
    assert drill.main(["2026-06", f"--seed={seed}"]) == 0
    printed = capsys.readouterr().out
    assert "12 days, 24 messages in both directions" in printed
    assert "RetailSales        24" in printed
    assert "0 documents differ" in printed


@pytest.mark.usefixtures("in_the_test_database")
def test_there_is_no_drill_without_a_month(books: TalkingBooks, capsys: pytest.CaptureFixture[str]) -> None:
    assert drill.main(["2026-06"]) == 1
    assert "Make its tax invoices first" in capsys.readouterr().err


class TwoSides(RuleBasedStateMachine):
    """Anything may happen to a message, and either side may be restored from an older copy. Once the line is good
    and nobody forgets anything any more, a few messages are enough."""

    books: ClassVar[TalkingBooks]
    folder: ClassVar[Path]

    def __init__(self) -> None:
        super().__init__()
        self.books.reset()
        self.file, self.copy = self.folder / "bas.sqlite", self.folder / "copy.sqlite"
        for file in (self.file, self.copy):
            file.unlink(missing_ok=True)
        self.bas = StandIn(self.file)
        self.to_bas: list[str] = []
        self.to_navision: list[str] = []
        self.memory: Any = None

    @precondition(lambda self: len(self.books.sales) < 8)
    @rule(amount=st.integers(1, 500))
    def a_day_passes(self, amount: int) -> None:
        self.books.next_day(amount)

    @precondition(lambda self: bool(self.books.sales))
    @rule(entry=st.integers(0, 7), amount=st.integers(1, 9))
    def goods_turn_out_to_have_cost_more(self, entry: int, amount: int) -> None:
        self.books.adjust_cost(self.books.sales[entry % len(self.books.sales)], -amount)

    @rule()
    def navision_speaks(self) -> None:
        self.to_bas.append(self.books.speak())

    @rule()
    def bas_speaks(self) -> None:
        self.to_navision.append(self.bas.make())

    @precondition(lambda self: bool(self.to_bas))
    @rule(which=st.integers(0, 3))
    def bas_hears_one_of_the_last_messages(self, which: int) -> None:
        self.bas.take(self.to_bas[-1 - which % len(self.to_bas)])

    @precondition(lambda self: bool(self.to_navision))
    @rule(which=st.integers(0, 3))
    def navision_hears_one_of_the_last_messages(self, which: int) -> None:
        self.books.hear(self.to_navision[-1 - which % len(self.to_navision)])

    @rule(closed=st.booleans())
    def the_accountants_close_or_open_the_first_days(self, closed: bool) -> None:
        self.bas.closed_until = str(JUNE_1 + DAY) if closed else ""

    @rule()
    def bas_is_backed_up(self) -> None:
        shutil.copy(self.file, self.copy)

    @precondition(lambda self: self.copy.exists())
    @rule()
    def bas_is_restored(self) -> None:
        self.bas.database.close()
        shutil.copy(self.copy, self.file)
        self.bas = StandIn(self.file, self.bas.closed_until)

    @rule()
    def navision_is_backed_up(self) -> None:
        self.memory = self.books.memory()

    @precondition(lambda self: self.memory is not None)
    @rule()
    def navision_is_restored(self) -> None:
        self.books.restore(*self.memory)

    def teardown(self) -> None:
        self.bas.closed_until = ""
        self.books.db.run("EXEC bas.SendRefusedAgain")
        settle(self.books, self.bas, most=6)
        self.bas.database.close()


def test_whatever_happens_to_the_messages_both_sides_agree_in_the_end(books: TalkingBooks, tmp_path: Path) -> None:
    TwoSides.books, TwoSides.folder = books, tmp_path
    run_state_machine_as_test(
        TwoSides,
        settings=settings(
            max_examples=15, stateful_step_count=25, deadline=None, suppress_health_check=list(HealthCheck)
        ),
    )
