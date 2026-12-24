"""The stocktaking app on a real SQL Server: its calls to the procedures, and its windows, worked by keyboard as a
person with a scanner would. `make app-test` builds the app first."""

from __future__ import annotations

import contextlib
import json
import os
import select
import shutil
import socket
import subprocess
import threading
import time
from collections.abc import Callable, Iterator
from pathlib import Path

import pytest
from conftest import AS_OF, COMPANY_DB, Company, Database

REPOSITORY = Path(__file__).parents[1]
BUILD = REPOSITORY / "stocktaking" / "build"
TOOLS = ("Xvfb", "openbox", "xdotool")
ITEMS = {"100001": "2000001000014", "100002": "2000001000021", "100003": ""}


def needs(*things: str) -> None:
    """What is missing skips the test on a laptop and fails it in the pipeline, which sets out to run it."""
    missing = [thing for thing in things if not (shutil.which(thing) or Path(thing).exists())]
    if missing and os.environ.get("CI"):
        pytest.fail(f"missing: {', '.join(missing)}")
    if missing:
        pytest.skip(f"missing: {', '.join(missing)}")


@pytest.fixture
def shops(company: Company, db: Database) -> Company:
    """Two stores and three items. S001 has 10 of the first and 1 of the second."""
    company.location("S001")
    company.location("S002")
    for item, code in ITEMS.items():
        company.item(item)
        if code:
            company.insert(
                "Item Cross Reference",
                {"Item No_": item, "Cross-Reference Type": 3, "Cross-Reference No_": code},
            )
    db.run("DELETE FROM nav.[Item] WHERE [No_] = N'1001'")
    db.run("UPDATE nav.[Item] SET [Unit Cost] = 12.5, [Description] = CONCAT(N'Іграшки ', [No_])")
    company.post("S001", 10, AS_OF, item="100001")
    company.post("S001", 1, AS_OF, item="100002")
    return company


def test_the_calls_to_the_procedures(shops: Company) -> None:
    program = str(BUILD / "stocktakingtests")
    needs(program)
    done = subprocess.run(  # noqa: S603 - the program that was just built
        [program, "--suite=TSqlServerTests", "--format=plain"],
        env=os.environ
        | {
            "STOCKTAKING_TEST_PORT": os.environ.get("NAVLAB_PORT", "14330"),
            "STOCKTAKING_TEST_DATABASE": COMPANY_DB,
        },
        capture_output=True,
        text=True,
        timeout=120,
        check=False,
    )
    assert done.returncode == 0, done.stdout + done.stderr
    assert "Number of run tests: 7" in done.stdout, done.stdout


@pytest.mark.parametrize(("role", "login"), [([], "nav_counter"), (["ROLE=supervisor"], "nav_supervisor")])
def test_make_count_hands_over_the_password_and_does_not_show_it(tmp_path: Path, role: list[str], login: str) -> None:
    # In place of the app, a program that says what it was given.
    program = tmp_path / "stocktaking" / "build" / "stocktaking"
    program.parent.mkdir(parents=True)
    program.write_text('#!/bin/sh\necho "given $STOCKTAKING_PASSWORD"\n', encoding="utf-8")
    program.chmod(0o755)
    passwords = {f"{name.upper()}_PASSWORD": f"secret-of-{name}" for name in ("nav_counter", "nav_supervisor")}
    shown = subprocess.run(  # noqa: S603
        ["make", "--file", str(REPOSITORY / "Makefile"), "count", *role],  # noqa: S607
        cwd=tmp_path,
        env=os.environ | passwords,
        capture_output=True,
        text=True,
        timeout=60,
        check=True,
    ).stdout
    assert f"--login={login} " in shown
    assert f"given secret-of-{login}" in shown
    assert shown.count("secret") == 1


class Wire:
    """The network between the app and the server. It can be cut, and mended again."""

    def __init__(self) -> None:
        self.listener = socket.create_server(("127.0.0.1", 0))
        self.port = self.listener.getsockname()[1]
        self.whole = threading.Event()
        self.whole.set()
        self.closed = False
        self.sockets: list[socket.socket] = []
        threading.Thread(target=self.accept, daemon=True).start()

    def accept(self) -> None:
        while not self.closed:
            try:
                client, _ = self.listener.accept()
            except OSError:
                return
            if not self.whole.is_set():
                client.close()
                continue
            server = socket.create_connection(("127.0.0.1", int(os.environ.get("NAVLAB_PORT", "14330"))))
            self.sockets += [client, server]
            threading.Thread(target=self.carry, args=(client, server), daemon=True).start()

    def carry(self, client: socket.socket, server: socket.socket) -> None:
        with contextlib.suppress(OSError, ValueError):
            while True:
                ready, _, _ = select.select([client, server], [], [])
                for source in ready:
                    data = source.recv(65536)
                    if not data:
                        return
                    (server if source is client else client).sendall(data)

    def cut(self) -> None:
        self.whole.clear()
        for end in self.sockets:
            with contextlib.suppress(OSError):
                end.shutdown(socket.SHUT_RDWR)
            end.close()
        self.sockets.clear()

    def mend(self) -> None:
        self.whole.set()

    def close(self) -> None:
        self.closed = True
        self.cut()
        self.listener.close()


class App:
    """The app on a screen that nobody sees, and the keys that somebody presses."""

    def __init__(self, folder: Path, port: int) -> None:
        self.folder = folder
        self.port = port
        self.running: list[subprocess.Popen[bytes]] = []
        read, write = os.pipe()
        self.start("Xvfb", "-displayfd", str(write), "-screen", "0", "1280x860x24", "-nolisten", "tcp", give=write)
        os.close(write)
        with os.fdopen(read) as answer:
            self.display = f":{answer.readline().strip()}"
        self.start("openbox")
        wait(self.manager_obeys, "the window manager")
        self.program: subprocess.Popen[bytes] | None = None

    def environment(self) -> dict[str, str]:
        return os.environ | {
            "DISPLAY": getattr(self, "display", ""),
            "HOME": str(self.folder),
            "QT_QPA_PLATFORM": "xcb",
            "LC_ALL": "C.UTF-8",
        }

    def manager_obeys(self) -> bool:
        """A window manager that has started may still be getting ready. A window that opens then can stay without the
        keyboard for good. It is ready when it does what it is told."""
        self.tool("set_num_desktops", "2")
        return self.tool("get_num_desktops").strip() == "2"

    def start(self, *command: str, give: int | None = None, **extra: str) -> subprocess.Popen[bytes]:
        process = subprocess.Popen(  # noqa: S603 - programs named in this file
            command, env=self.environment() | extra, pass_fds=() if give is None else (give,)
        )
        self.running.append(process)
        return process

    def open(self, login: str, name: str) -> None:
        self.program = self.start(
            str(BUILD / "stocktaking"),
            "--host=127.0.0.1",
            f"--port={self.port}",
            f"--database={COMPANY_DB}",
            f"--login={login}",
            f"--name={name}",
            f"--folder={self.folder}",
            STOCKTAKING_PASSWORD=os.environ[f"{login.upper()}_PASSWORD"],
        )
        self.see("Інвентаризація")

    def tool(self, *arguments: str) -> str:
        return subprocess.run(  # noqa: S603
            ["xdotool", *arguments],  # noqa: S607
            env=self.environment(),
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        ).stdout

    def see(self, title: str) -> None:
        """Waits for a window with this title to be in front."""
        wait(lambda: self.tool("getactivewindow", "getwindowname").strip() == title, f"the window {title}")
        time.sleep(0.5)

    def press(self, *keys: str) -> None:
        for key in keys:
            self.tool("key", key)
            time.sleep(0.2)

    def scan(self, *codes: str) -> None:
        """A scanner types the code and presses Enter."""
        for code in codes:
            self.tool("type", "--delay", "5", code)
            self.press("Return")

    def crash(self) -> None:
        assert self.program is not None
        self.program.kill()
        self.program.wait()

    def kept(self) -> int:
        """Scans in the app's file."""
        [file] = self.folder.rglob("*.scans")
        return sum("scan" in json.loads(line) for line in file.read_text(encoding="utf-8").splitlines())

    def close(self) -> None:
        for process in reversed(self.running):
            process.kill()
            process.wait()


def wait(condition: Callable[[], bool], what: str, seconds: float = 45) -> None:
    deadline = time.monotonic() + seconds
    while not condition():
        assert time.monotonic() < deadline, f"waited {seconds} seconds for {what}"
        time.sleep(0.1)


@pytest.fixture
def wire() -> Iterator[Wire]:
    wire = Wire()
    yield wire
    wire.close()


@pytest.fixture
def app(shops: Company, wire: Wire, tmp_path: Path) -> Iterator[App]:
    needs(str(BUILD / "stocktaking"), *TOOLS)
    app = App(tmp_path, wire.port)
    yield app
    app.close()


def scans(db: Database) -> list[tuple[str, int]]:
    rows = db.rows("SELECT ItemNo, Quantity FROM cnt.Scan ORDER BY ScanNo")
    return [(row["ItemNo"], row["Quantity"]) for row in rows]


def test_what_is_counted_without_a_connection_arrives_later_and_once(app: App, wire: Wire, db: Database) -> None:
    count = db.value("EXEC cnt.StartCount N'S001', N'Ірина'")
    app.open("nav_counter", "Олена")
    app.press("Return")  # signs in
    time.sleep(2)
    app.press("Return")  # joins the only count
    app.see("Інвентаризація")
    app.scan(ITEMS["100001"], f"3*{ITEMS['100001']}")
    wait(lambda: scans(db) == [("100001", 1), ("100001", 3)], "the first two scans")
    [row] = db.rows("SELECT TOP (1) CountedBy, StockCountId FROM cnt.Scan")
    assert (row["CountedBy"], row["StockCountId"]) == ("Олена", count)

    wire.cut()
    app.scan("5*100001", "4006381333931", ITEMS["100002"])  # the second code belongs to nothing here
    wait(lambda: app.kept() == 4, "two more scans in the file")
    assert len(scans(db)) == 2
    app.crash()

    # The program is started again, and the connection is back.
    wire.mend()
    app.open("nav_counter", "Олена")
    app.press("Return")
    time.sleep(2)
    app.press("Return")
    wait(lambda: len(scans(db)) == 4, "the scans from before the crash")
    app.scan("100001")
    wait(lambda: len(scans(db)) == 5, "a new scan")
    assert scans(db) == [("100001", 1), ("100001", 3), ("100001", 5), ("100002", 1), ("100001", 1)]
    db.run("EXEC cnt.CloseCount %d, N'Ірина'", count)
    assert db.rows("EXEC cnt.ListJournalLines %d", count) == []
    wait(lambda: app.kept() == 5, "nothing more in the file")


def test_a_supervisor_counts_a_store_from_beginning_to_end(app: App, wire: Wire, db: Database) -> None:
    app.open("nav_supervisor", "Ірина")
    app.press("Return")
    time.sleep(2)
    # Nobody counts anywhere yet. From the empty list to the places, the second of which is S001, and to the button.
    app.press("Tab", "Down", "Down", "Tab", "space")
    wait(lambda: db.rows("EXEC cnt.ListOpenCounts") != [], "the count")
    [count] = db.rows("EXEC cnt.ListOpenCounts")
    assert (count["LocationCode"], count["StartedBy"]) == ("S001", "Ірина")
    app.see("Інвентаризація")
    time.sleep(1)
    app.scan(f"8*{ITEMS['100001']}", "3*100003")
    app.press("F8")  # takes the last one back
    wait(lambda: scans(db) == [("100001", 8), ("100003", 3), ("100003", -3)], "the scans")

    # The connection breaks and comes back while nobody asks for anything. The next question still gets its answer.
    wire.cut()
    wire.mend()
    app.press("F9")
    app.see("Розбіжності")
    # From the list past refresh, recount and cancel to the button that closes the count.
    app.press("Tab", "Tab", "Tab", "Tab", "space")
    app.see("Інвентаризація")
    app.press("Tab", "space")  # not the button that Enter would press
    time.sleep(1)
    app.press("Tab", "space")  # what nobody has scanned is gone
    wait(lambda: db.value("SELECT Status FROM cnt.StockCount") == "Closed", "the end of the count")
    lines = db.rows("EXEC cnt.ListJournalLines %d", count["StockCountId"])
    assert {line["ItemNo"]: (line["QtyCalculated"], line["QtyPhysInventory"]) for line in lines} == {
        "100001": (10, 8),
        "100002": (1, 0),
    }
