"""The month as a workbook. Excel works its formulas out again when it opens the file, and nothing may change then."""

from __future__ import annotations

import dataclasses
import re
import zipfile
from pathlib import Path
from typing import Any

import openpyxl
import pytest
import words
from figures import Figures, Month
from made_up_month import item, made_up_month, margin, whole
from openpyxl.utils import get_column_letter
from workbook import Workbook

REFERENCE = (
    r"(?:'(?P<sheet>[^']+)'!)?\$?(?P<column>[A-Z]+)\$?(?P<row>\d+)(?::\$?(?P<last_column>[A-Z]+)\$?(?P<last_row>\d+))?"
)


class Excel:
    """Does what Excel does with the few functions that the workbook uses."""

    def __init__(self, path: Path) -> None:
        self.formulas = openpyxl.load_workbook(path)

    def cell(self, sheet: str, name: str) -> Any:
        value = self.formulas[sheet][name].value
        return self.work_out(sheet, value[1:]) if isinstance(value, str) and value.startswith("=") else value

    def work_out(self, sheet: str, formula: str) -> Any:
        if formula.startswith("IF("):
            # Every IF of the workbook leaves a cell empty when there is nothing to divide by or to compare with.
            condition, _, otherwise = formula[3:-1].partition(',"",')
            left, right = (self.work_out(sheet, side) for side in condition.rsplit("=", 1))
            # A blank cell equals zero and an empty text. These two do not equal each other.
            is_met = left == right or (None in (left, right) and not (left or right))
            return "" if is_met else self.work_out(sheet, otherwise)

        def look_up(match: re.Match[str]) -> str:
            if match["text"] is not None:
                return repr(match["text"])
            where, first = match["sheet"] or sheet, f"{match['column']}{match['row']}"
            if not match["last_row"]:
                return repr(self.cell(where, first))
            cells = self.formulas[where][f"{first}:{match['last_column']}{match['last_row']}"]
            return repr([self.cell(where, cell.coordinate) for row in cells for cell in row])

        expression = re.sub(rf'"(?P<text>[^"]*)"|{REFERENCE}', look_up, formula)
        return eval(expression, FUNCTIONS)  # noqa: S307 - a formula of ours


def total(cells: list[Any]) -> float:
    return sum(cell for cell in cells if isinstance(cell, int | float))


def subtotal(kind: int, cells: list[Any]) -> float:
    assert kind == 109  # the sum of the rows that a filter leaves
    return total(cells)


def sum_ifs(cells: list[Any], *conditions: Any) -> float:
    ranges, wanted = conditions[::2], conditions[1::2]
    rows = zip(cells, *ranges, strict=True)
    return total([cell for cell, *row in rows if all((a or "") == b for a, b in zip(row, wanted, strict=True))])


def count_ifs(*conditions: Any) -> float:
    return sum_ifs([1] * len(conditions[0]), *conditions)


FUNCTIONS = {"SUM": total, "SUBTOTAL": subtotal, "SUMIFS": sum_ifs, "COUNTIFS": count_ifs}


@pytest.fixture
def path(tmp_path: Path) -> Path:
    return tmp_path / "month.xlsx"


def first_month() -> Figures:
    """With nothing before it, so with much to divide by zero."""
    changes = [margin("Toys", 0, 0, 0, 0, 600, 0)]
    return dataclasses.replace(
        made_up_month(), before=whole(Month(2025, 10)), margin=dict.fromkeys(("category", "store", "item"), changes)
    )


@pytest.mark.parametrize("figures", [made_up_month(), first_month()], ids=["november", "the first month"])
def test_every_formula_gives_what_the_program_has_written(figures: Figures, path: Path) -> None:
    """Programs that only show a workbook, as a mail does, take the values from the file."""
    Workbook(path, figures).write()
    excel, written = Excel(path), openpyxl.load_workbook(path, data_only=True)
    checked = 0
    for sheet in excel.formulas:
        for cell in (cell for row in sheet.iter_rows() for cell in row if cell.data_type == "f"):
            expected = written[sheet.title][cell.coordinate].value
            found = excel.cell(sheet.title, cell.coordinate)
            assert found == (pytest.approx(expected) if expected is not None else ""), (sheet.title, cell.coordinate)
            checked += 1
    assert checked > 150


def test_totals_and_filters_have_every_row(path: Path) -> None:
    Workbook(path, made_up_month()).write()
    book = openpyxl.load_workbook(path)
    tables = [sheet for sheet in book if sheet.auto_filter.ref]
    assert len(tables) == 10
    for sheet in tables:
        assert sheet["A4"].value == "Разом"
        headings = [cell.value for cell in sheet[5] if cell.value]
        last_row = max(cell.row for cell in sheet["A"] if cell.value is not None)
        assert sheet.auto_filter.ref == f"A5:{sheet.cell(last_row, len(headings)).coordinate}"
        for total_cell in (cell for cell in sheet[4] if str(cell.value).startswith("=SUBTOTAL")):
            letter = get_column_letter(total_cell.column or 0)
            assert total_cell.value == f"=SUBTOTAL(109,{letter}6:{letter}{last_row})"


def test_the_summary(path: Path) -> None:
    Workbook(path, made_up_month()).write()
    sheet = openpyxl.load_workbook(path, data_only=True)["Зведення"]
    lines: dict[Any, Any] = {row[0]: row[1:] for row in sheet.iter_rows(max_col=5, values_only=True)}
    assert lines["Показник"] == ("листопад 2026", "жовтень 2026", "Зміна", "Зміна, %")
    assert lines["Маржа"] == (3220, 3200, 20, pytest.approx(20 / 3200))
    assert lines["Маржа, % продажів"] == (0.25, 0.25, 0, None)
    assert lines["Запасу вистачить на, днів"] == (15, None, None, None)
    assert lines["Товар, старший за 180 днів"] == (100, None, None, None)
    assert lines["Різниця складу з головною книгою"] == (102, None, None, None)


def test_the_classes(path: Path) -> None:
    Workbook(path, made_up_month()).write()
    sheet = openpyxl.load_workbook(path, data_only=True)["ABC-XYZ"]
    lines: dict[tuple[str, str], tuple[Any, ...]] = {}
    for name, *cells in sheet.iter_rows(min_row=5, max_col=6, values_only=True):
        if cells[0] == "X":
            title = name
        elif name:
            lines[str(title), str(name)] = tuple(cells)
    assert lines["Кількість товарів", "A"] == (1, 0, 0, 0, 1)
    assert lines["Частка продажів", "B"] == (0, 0, 0.2, 0, 0.2)
    assert lines["Частка запасів", "B"] == (0, 0, 0.8, 0, 0.8)
    assert lines["Частка запасів", "N"] == (0, 0, 0, 0.1, 0.1)


def test_the_list_of_items(path: Path) -> None:
    Workbook(path, made_up_month()).write()
    sheet = openpyxl.load_workbook(path, data_only=True)["Товари"]
    headings, bear = ([cell.value for cell in sheet[row]] for row in (5, 6))
    assert dict(zip(headings, bear, strict=True)) == {
        "Товар": "Bear",
        "Назва": "Bear",
        "Категорія": "Toys",
        "ABC": "A",
        "XYZ": "X",
        "Продано штук": 800,
        "Продажі": 800,
        "Маржа": 200,
        "Маржа, %": 0.25,
        # The report has these in percent, and a cell has shares.
        "Частка продажів": 0.01,
        "Разом з більшими": 0.01,
        "Відхилення від очікуваного": 0.12,
        "Штук за тиждень": 1,
        "Запас": 100,
    }


def test_the_charts_show_their_tables(path: Path) -> None:
    figures = made_up_month()
    Workbook(path, figures).write()
    excel = Excel(path)
    with zipfile.ZipFile(path) as archive:
        charts = [
            re.findall(r"<c:f>([^<]+)</c:f>", archive.read(name).decode())
            for name in sorted(archive.namelist())
            if name.startswith("xl/charts/chart")
        ]
    shown = [[excel.work_out("", reference) for reference in chart] for chart in charts]
    assert shown[0] == [list(words.EFFECTS.values()), [figures.total(field) for field in words.EFFECTS]]
    for chart, by in zip(shown[1:], ("category", "store"), strict=True):
        rows = figures.aged[by]
        assert chart[::2] == [[row["Name"] for row in rows]] * len(words.AGES)
        assert chart[1::2] == [[row[field] for row in rows] for field in words.AGES]


@pytest.mark.parametrize("name", ["=HYPERLINK(1)", "+1+1", "@SUM(1)", "-1"])
def test_a_name_that_looks_like_a_formula_is_text(name: str, path: Path) -> None:
    """Names come from the item card, where anybody may have typed anything."""
    changes = [margin(name, 900, -500, -100, 20, 0, 0)]
    month = dataclasses.replace(
        made_up_month(),
        classes=[item(name, "AX", 800, 100)],
        margin=dict.fromkeys(("category", "store", "item"), changes),
    )
    Workbook(path, month).write()
    book = openpyxl.load_workbook(path)
    for sheet in ("Товари", "Маржа, товари"):
        assert (book[sheet]["B6"].value, book[sheet]["B6"].data_type) == (name, "s")
