"""The month as an Excel workbook. Whatever follows from other cells is a formula, so that totals go with the filters
and every figure can be traced."""

from __future__ import annotations

import datetime as dt
import operator
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import words
import xlsxwriter
from figures import OLD_DAYS, WEEKS, Figures, Row
from xlsxwriter.utility import xl_col_to_name, xl_rowcol_to_cell

type Value = Any  # a number, a text, a day or nothing

# The totals are above the rows, where a filter does not push them out of sight.
TITLE, NOTE, TOTALS, HEADER, FIRST = 0, 1, 3, 4, 5
A4 = 9

BLUE, PALE_BLUE, GRAY = "#1b64be", "#e8f0fa", "#666666"
KINDS: dict[str, Row] = {
    "text": {"num_format": "@", "indent": 1},
    "plain": {},
    "letter": {"num_format": "@", "align": "center"},
    "money": {"num_format": '#,##0.00;[Red]-#,##0.00;"-"'},
    "pieces": {"num_format": '#,##0;[Red]-#,##0;"-"'},
    "decimal": {"num_format": "#,##0.0"},
    "share": {"num_format": "0.0%;[Red]-0.0%"},
    "date": {"num_format": "dd.mm.yyyy", "align": "center"},
    "number": {"align": "right"},  # the heading over numbers
}
LOOKS: dict[str, Row] = {
    "": {},
    "total": {"bold": True, "bg_color": PALE_BLUE, "bottom": 6, "bottom_color": BLUE},
    "header": {"bold": True, "font_color": "white", "bg_color": BLUE, "text_wrap": True, "valign": "vcenter"},
    "title": {"bold": True, "font_size": 14},
    "note": {"font_color": GRAY},
}
OPERATORS = {"+": operator.add, "-": operator.sub, "*": operator.mul, "/": operator.truediv}


@dataclass(frozen=True)
class Column:
    title: str
    kind: str
    field: str
    width: float = 15
    adds_up: bool = False
    # Fields and numbers with an operator between each two, worked out from left to right.
    formula: tuple[str | int, ...] = ()


class Workbook:
    def __init__(self, path: Path, figures: Figures) -> None:
        self.figures = figures
        self.now, self.before = words.name(figures.now), words.name(figures.before)
        self.against = words.against(figures.before)
        self.last_day = words.day(figures.now.last)
        self.categories = {row["ItemCategoryCode"]: row["ItemCategoryName"] for row in figures.turnover}
        self.book = xlsxwriter.Workbook(path)
        self.book.set_properties(
            {
                "title": f"Lab Retail: {self.now}",
                "author": "nav-retail-lab",
                "created": figures.read_at.replace(tzinfo=None),
            }
        )
        self.styles: dict[tuple[str, str], Any] = {}

    def style(self, kind: str, look: str = "") -> Any:
        if (kind, look) not in self.styles:
            font = {"font_name": "Arial", "font_size": 10}
            self.styles[kind, look] = self.book.add_format(font | KINDS[kind] | LOOKS[look])
        return self.styles[kind, look]

    def sheet(self, name: str, title: str, note: str) -> Any:
        sheet = self.book.add_worksheet(name)
        sheet.hide_gridlines(2)
        sheet.set_landscape()
        sheet.set_paper(A4)
        sheet.fit_to_pages(1, 0)
        sheet.set_footer(f"&L{title}&RСторінка &P з &N")
        sheet.write_string(TITLE, 0, title, self.style("plain", "title"))
        sheet.write_string(NOTE, 0, note, self.style("plain", "note"))
        return sheet

    def table(self, name: str, title: str, note: str, columns: Sequence[Column], rows: Sequence[Row]) -> None:
        """A sheet with one table."""
        sheet = self.sheet(name, title, note)
        fields = [column.field for column in columns]
        last = FIRST + max(len(rows), 1) - 1

        def formula(column: Column, line: int) -> str:
            """=F6/E6, or nothing where the last term is a zero to divide by."""
            terms = [
                xl_rowcol_to_cell(line, fields.index(term)) if term in fields else str(term) for term in column.formula
            ]
            text = "".join(terms)
            return f'=IF({terms[terms.index("/") + 1]}=0,"",{text})' if "/" in terms else f"={text}"

        rows = [complete(row, columns) for row in rows]
        for line, row in enumerate(rows, FIRST):
            for index, column in enumerate(columns):
                style = self.style(column.kind)
                if column.formula:
                    sheet.write_formula(line, index, formula(column, line), style, row[column.field])
                else:
                    write(sheet, line, index, row[column.field], style)
        totals: Row = {column.field: sum(row[column.field] for row in rows) for column in columns if column.adds_up}
        for index, column in enumerate(columns):
            sheet.set_column(index, index, column.width)
            sheet.write_string(HEADER, index, column.title, self.style(heading(column.kind), "header"))
            style = self.style(column.kind, "total")
            if column.adds_up:
                letter = xl_col_to_name(index)
                total = f"=SUBTOTAL(109,{letter}{FIRST + 1}:{letter}{last + 1})"
                sheet.write_formula(TOTALS, index, total, style, float(totals[column.field]))
            elif column.formula and all(term in totals for term in column.formula if term in fields):
                totals[column.field] = work_out(column.formula, totals)
                sheet.write_formula(TOTALS, index, formula(column, TOTALS), style, totals[column.field])
            else:
                write(sheet, TOTALS, index, "" if index else "Разом", style)
        sheet.set_row(HEADER, 40)
        sheet.freeze_panes(FIRST, 2)
        sheet.repeat_rows(TOTALS, HEADER)
        sheet.autofilter(HEADER, 0, last, len(columns) - 1)

    def margin(self, by: str, name: str, title: str) -> None:
        note = f"{self.now} {self.against}, гривні без ПДВ. Впливи разом дають зміну маржі."
        columns = [
            Column("Код", "text", "Code", 12),
            Column("Назва", "text", "Name", 36),
            Column(f"Продажі, {self.before}", "money", "SalesBefore", adds_up=True),
            Column(f"Маржа, {self.before}", "money", "MarginBefore", adds_up=True),
            Column(
                f"Маржа, %, {self.before}", "share", "ShareBefore", 12, formula=("MarginBefore", "/", "SalesBefore")
            ),
            Column(f"Продажі, {self.now}", "money", "SalesNow", adds_up=True),
            Column(f"Маржа, {self.now}", "money", "MarginNow", adds_up=True),
            Column(f"Маржа, %, {self.now}", "share", "ShareNow", 12, formula=("MarginNow", "/", "SalesNow")),
            Column("Зміна маржі", "money", "Change", formula=("MarginNow", "-", "MarginBefore")),
            *(Column(title, "money", field, adds_up=True) for field, title in words.EFFECTS.items()),
        ]
        self.table(name, title, note, columns, self.figures.margin[by])

    def turnover(self) -> None:
        note = f"{self.now}, гривні за собівартістю. Середній запас рахується за залишками кожного дня."
        columns = [
            Column("Категорія", "text", "ItemCategoryCode", 14),
            Column("Назва", "text", "ItemCategoryName", 26),
            Column("Запас на початок", "money", "OpeningValue", adds_up=True),
            Column("Запас на кінець", "money", "ClosingValue", adds_up=True),
            Column("Середній запас", "money", "AverageValue", adds_up=True),
            Column("Собівартість проданого", "money", "CostOfGoodsSold", adds_up=True),
            Column(
                "Запасу на, днів", "decimal", "Days", 12,
                formula=("AverageValue", "/", "CostOfGoodsSold", "*", self.figures.now.days),
            ),
        ]  # fmt: skip
        self.table("Обертання", "Обертання запасів", note, columns, self.figures.turnover)

    def aged(self, by: str, name: str, title: str) -> None:
        note = (
            f"Запас на {self.last_day} за часом від приходу на компанію, гривні за собівартістю."
            " Переміщення між складом і магазинами віку не змінює."
        )
        columns = [
            Column("Код", "text", "Code", 12),
            Column("Назва", "text", "Name", 28),
            Column("Штук", "pieces", "Quantity", 11, adds_up=True),
            Column("Вартість", "money", "CostAmount", adds_up=True),
            *(Column(title, "money", field, adds_up=True) for field, title in words.AGES.items()),
            Column(f"Старше {OLD_DAYS} днів", "money", "Old", adds_up=True, formula=("UpTo365Days", "+", "Older")),
            Column("Частка старшого", "share", "OldShare", 11, formula=("Old", "/", "CostAmount")),
            Column("Середній вік, днів", "decimal", "AverageDays", 11),
        ]
        self.table(name, title, note, columns, self.figures.aged[by])

    def oldest(self) -> None:
        note = (
            f"Товар, який на {self.last_day} є в компанії понад {OLD_DAYS} днів."
            " Останні дві колонки: де його продають найкраще і скільки там продали за 90 днів."
        )
        columns = [
            Column("Де лежить", "text", "LocationCode", 11),
            Column("Товар", "text", "ItemNo", 11),
            Column("Назва", "text", "ItemDescription", 34),
            Column("Штук", "pieces", "Quantity", 9, adds_up=True),
            Column("Вартість", "money", "CostAmount", adds_up=True),
            Column("Днів у компанії", "pieces", "Days", 11),
            Column("Прийшов у компанію", "date", "ArrivedOn", 12),
            Column("Тут від", "date", "HereSince", 12),
            Column("Останній продаж тут", "date", "LastSold", 12),
            Column("Продано тут за 90 днів", "pieces", "SoldIn90Days", 11),
            Column("Найкраще продає", "text", "BestStore", 11),
            Column("Продано там за 90 днів", "pieces", "SoldThere", 11),
        ]
        self.table("Давні запаси", "Товар, який залежався", note, columns, self.figures.oldest)

    def classes(self) -> None:
        note = (
            f"{WEEKS} тижнів до {self.last_day}. A дають перші 80 % продажів, B наступні 15 %,"
            " C решту, N не продавались. X продаються рівно, Y з коливаннями, Z непередбачувано; сезон категорії"
            " враховано."
        )
        columns = [
            Column("Товар", "text", "ItemNo", 11),
            Column("Назва", "text", "ItemDescription", 34),
            Column("Категорія", "text", "Category", 24),
            Column("ABC", "letter", "Abc", 7),
            Column("XYZ", "letter", "Xyz", 7),
            Column("Продано штук", "pieces", "SoldQty", 11, adds_up=True),
            Column("Продажі", "money", "SalesAmount", adds_up=True),
            Column("Маржа", "money", "MarginAmount", adds_up=True),
            Column("Маржа, %", "share", "MarginShare", 10, formula=("MarginAmount", "/", "SalesAmount")),
            Column("Частка продажів", "share", "Share", 10),
            Column("Разом з більшими", "share", "UpToHere", 10),
            Column("Штук за тиждень", "decimal", "WeeklyQty", 10),
            Column("Відхилення від очікуваного", "share", "Variation", 12),
            Column("Запас", "money", "StockValue", adds_up=True),
        ]
        rows = [
            row
            | {
                "Category": self.categories.get(row["ItemCategoryCode"], row["ItemCategoryCode"]),
                "Share": hundredth(row["SharePercent"]),
                "UpToHere": hundredth(row["UpToHerePercent"]),
                "Variation": hundredth(row["VariationPercent"]),
            }
            for row in self.figures.classes
        ]
        self.table("Товари", "Товари за класами ABC і XYZ", note, columns, rows)

    def ledger(self) -> None:
        note = (
            f"Вартість запасу на {self.last_day} проти залишків рахунків у головній книзі."
            " Причини разом пояснюють усю різницю, тож в останній колонці має бути нуль."
        )
        columns = [
            Column("Рахунок", "text", "AccountNo", 10),
            Column("Назва", "text", "AccountName", 30),
            Column("На складі", "money", "StockValue", adds_up=True),
            Column("У головній книзі", "money", "Balance", adds_up=True),
            Column("Різниця", "money", "Difference", adds_up=True, formula=("StockValue", "-", "Balance")),
            *(Column(title, "money", field, adds_up=True) for field, title in words.CAUSES.items()),
            Column(
                "Не пояснено", "money", "Unexplained", adds_up=True,
                formula=("Difference", *(term for field in words.CAUSES for term in ("-", field))),
            ),
        ]  # fmt: skip
        self.table("Головна книга", "Склад і головна книга", note, columns, self.figures.accounts)

    def differences(self) -> None:
        note = "Звідки береться різниця. Сума більша за нуль означає, що її бракує в головній книзі."
        columns = [
            Column("Причина", "text", "Why", 26),
            Column("Рахунок", "text", "AccountNo", 10),
            Column("Місце", "text", "LocationCode", 11),
            Column("Від", "date", "FirstDay", 12),
            Column("До", "date", "LastDay", 12),
            Column("Сума", "money", "Amount", adds_up=True),
            Column("Інший рахунок", "text", "OtherAccountNo", 12),
            Column("Інший день", "date", "OtherDay", 12),
            Column("Документ", "text", "Reference", 50),
        ]
        rows = [row | {"Why": words.cause(row["Cause"])} for row in self.figures.differences]
        self.table("Розбіжності", "Причини розбіжностей", note, columns, rows)

    def write(self) -> None:
        self.margin("category", "Маржа, категорії", "Що змінило маржу, за категоріями")
        self.margin("store", "Маржа, магазини", "Що змінило маржу, за магазинами")
        self.margin("item", "Маржа, товари", "Що змінило маржу, за товарами")
        self.classes()
        self.turnover()
        self.aged("category", "Вік, категорії", "Вік запасів за категоріями")
        self.aged("store", "Вік, магазини", "Вік запасів за місцями")
        self.oldest()
        self.ledger()
        self.differences()
        self.book.close()


def heading(kind: str) -> str:
    return {"text": "text", "letter": "letter", "date": "letter"}.get(kind, "number")


def complete(row: Row, columns: Sequence[Column]) -> Row:
    """The row with what Excel will make of its formulas. Programs that only show a workbook take that from the file."""
    row = dict(row)
    for column in columns:
        if column.formula:
            row[column.field] = work_out(column.formula, row)
    return row


def work_out(formula: Sequence[str | int], row: Row) -> Value:
    terms = [row.get(term, term) if isinstance(term, str) else term for term in formula]
    result = terms[0]
    for sign, term in zip(terms[1::2], terms[2::2], strict=True):
        if sign == "/" and not term:
            return ""
        result = OPERATORS[str(sign)](result, term)
    return result


def hundredth(percent: Value) -> Value:
    return None if percent is None else percent / 100


def write(sheet: Any, line: int, index: int, value: Value, style: Any) -> None:
    """Text stays text, even if it begins like a formula."""
    if value is None or value == "":
        sheet.write_blank(line, index, None, style)
    elif isinstance(value, str):
        sheet.write_string(line, index, value, style)
    elif isinstance(value, dt.date):
        sheet.write_datetime(line, index, value, style)
    else:
        sheet.write_number(line, index, value, style)
