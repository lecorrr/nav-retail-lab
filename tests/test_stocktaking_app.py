"""The stocktaking app's calls to the procedures, on a real SQL Server. `make app-test` builds the program first."""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

import pytest
from conftest import AS_OF, COMPANY_DB, Company, Database

REPOSITORY = Path(__file__).parents[1]
BUILD = REPOSITORY / "stocktaking" / "build"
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
