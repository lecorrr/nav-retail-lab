"""What `make month` runs: the reports on a month as an Excel workbook and as a web page, both from the same figures."""

from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path
from typing import Any

import pymssql
from figures import Figures, Month, NothingSold, Row, read
from page import render
from workbook import Workbook

FOLDER = Path(__file__).parent / "months"


def month(text: str) -> Month:
    try:
        return Month.parse(text)
    except ValueError as mistake:
        raise argparse.ArgumentTypeError(str(mistake)) from mistake


def read_from_database(chosen: Month, compared_with: Month) -> Figures:
    """Signs in as the user that may run reports and nothing else."""
    connection = pymssql.connect(
        server=os.environ.get("NAVLAB_HOST", "127.0.0.1"),
        port=os.environ.get("NAVLAB_PORT", "14330"),
        user="nav_reports",
        password=os.environ["NAV_REPORTS_PASSWORD"],
        database=os.environ.get("NAVLAB_DATABASE", "nav_lab"),
        autocommit=True,
        login_timeout=10,
        timeout=1800,
    )

    def ask(statement: str, *values: Any) -> list[Row]:
        with connection.cursor(as_dict=True) as cursor:
            cursor.execute(statement, values)
            return list(cursor.fetchall()) if cursor.description else []

    try:
        return read(ask, chosen, compared_with)
    finally:
        connection.close()


def main(arguments: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("month", type=month, help="such as 2026-11")
    parser.add_argument("--against", type=month, help="the month to compare it with; the one before if left out")
    parser.add_argument("--note", default="", help="a sentence for the foot of the web page")
    parser.add_argument("--folder", type=Path, default=FOLDER)
    chosen = parser.parse_args(arguments)
    try:
        figures = read_from_database(chosen.month, chosen.against or chosen.month.before)
    except NothingSold:
        print(f"Nothing was sold in {chosen.month}, so there is nothing to report on.", file=sys.stderr)
        return 1
    chosen.folder.mkdir(parents=True, exist_ok=True)
    workbook, web_page = (chosen.folder / f"{chosen.month}.{ending}" for ending in ("xlsx", "html"))
    Workbook(workbook, figures).write()
    web_page.write_text(render(figures, chosen.note), encoding="utf-8")
    print(f"{workbook}\n{web_page}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
