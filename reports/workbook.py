"""The month as an Excel workbook. Whatever follows from other cells is a formula, so that totals go with the filters
and every figure can be traced."""

from __future__ import annotations

import datetime as dt
import operator
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any, NamedTuple

import words
import xlsxwriter
from figures import OLD_DAYS, WEEKS, Figures, Row
from xlsxwriter.utility import xl_col_to_name, xl_rowcol_to_cell

type Value = Any  # a number, a text, a day or nothing

# The totals are above the rows, where a filter does not push them out of sight.
TITLE, NOTE, TOTALS, HEADER, FIRST = 0, 1, 3, 4, 5
A4 = 9

BLUE, PALE_BLUE, RED, GRAY = "#1b64be", "#e8f0fa", "#dc3c3d", "#666666"
AGE_BLUES = ("#84b9f3", "#519ced", "#257de0", "#1b64be", "#0e3d7e")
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
    "sentence": {"text_wrap": True, "valign": "top", "font_size": 11},
    "bold": {"bold": True},
    "link": {"font_color": BLUE, "underline": 1},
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


class Cell(NamedTuple):
    """A cell that other sheets refer to, and what it shows."""

    reference: str
    value: Value


@dataclass(frozen=True)
class Table:
    sheet: str
    columns: Sequence[Column]
    rows: int
    totals: Row

    def column(self, field: str) -> int:
        return [column.field for column in self.columns].index(field)

    def total(self, field: str) -> Cell:
        cell = xl_rowcol_to_cell(TOTALS, self.column(field), row_abs=True, col_abs=True)
        return Cell(f"'{self.sheet}'!{cell}", self.totals[field])

    def range(self, field: str) -> str:
        letter = xl_col_to_name(self.column(field), col_abs=True)
        return f"'{self.sheet}'!{letter}${FIRST + 1}:{letter}${FIRST + max(self.rows, 1)}"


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

    def table(self, name: str, title: str, note: str, columns: Sequence[Column], rows: Sequence[Row]) -> Table:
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
        return Table(name, columns, len(rows), totals)

    def margin(self, by: str, name: str, title: str) -> Table:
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
        return self.table(name, title, note, columns, self.figures.margin[by])

    def turnover(self) -> Table:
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
        return self.table("Обертання", "Обертання запасів", note, columns, self.figures.turnover)

    def aged(self, by: str, name: str, title: str) -> Table:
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
        table = self.table(name, title, note, columns, self.figures.aged[by])
        chart = self.book.add_chart({"type": "bar", "subtype": "percent_stacked"})
        for (field, label), color in zip(words.AGES.items(), AGE_BLUES, strict=True):
            chart.add_series(
                {
                    "name": label,
                    "categories": f"={table.range('Name')}",
                    "values": f"={table.range(field)}",
                    "fill": {"color": color},
                    "border": {"color": "white"},
                    "gap": 60,
                }
            )
        self.finish(chart, "Склад запасу за віком", height=90 + 28 * table.rows)
        chart.set_y_axis({"reverse": True, "num_font": {"name": "Arial"}})
        chart.set_x_axis({"num_format": "0%", "major_gridlines": {"visible": True, "line": {"color": "#e7e7e7"}}})
        self.book.get_worksheet_by_name(name).insert_chart(FIRST + table.rows + 2, 1, chart)
        return table

    def oldest(self) -> Table:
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
        return self.table("Давні запаси", "Товар, який залежався", note, columns, self.figures.oldest)

    def classes(self) -> Table:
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
        return self.table("Товари", "Товари за класами ABC і XYZ", note, columns, rows)

    def matrix(self, classes: Table) -> None:
        """The nine classes as four small tables that count on the sheet with the items."""
        note = "Рахується з аркуша «Товари». Частка запасів, більша за частку продажів, означає гроші, що лежать."
        sheet = self.sheet("ABC-XYZ", "Класи товарів", note)
        sheet.set_column(0, 0, 30)
        sheet.set_column(1, 5, 12)
        line = HEADER
        for title, field in (
            ("Кількість товарів", ""),
            ("Частка продажів", "SalesAmount"),
            ("Частка маржі", "MarginAmount"),
            ("Частка запасів", "StockValue"),
        ):
            for index, text in enumerate((title, "X", "Y", "Z", "без класу", "Разом")):
                sheet.write_string(line, index, text, self.style("number" if index else "text", "header"))
            whole = f"SUM({classes.range(field)})" if field else ""
            total = sum(row[field] for row in self.figures.classes) if field else 1
            kind = "share" if field else "pieces"
            for down, letter in enumerate("ABCN", line + 1):
                sheet.write_string(down, 0, letter, self.style("text", "bold"))
                criteria = f"{classes.range('Abc')},$A{down + 1}"
                for across, steadiness in enumerate(("X", "Y", "Z", "", None), 1):
                    chosen = [
                        row
                        for row in self.figures.classes
                        if row["Abc"] == letter and (steadiness is None or row["Xyz"] == steadiness)
                    ]
                    where = "" if steadiness is None else f',{classes.range("Xyz")},"{steadiness}"'
                    if field:
                        text = f'=IF({whole}=0,"",SUMIFS({classes.range(field)},{criteria}{where})/{whole})'
                        value = sum(row[field] for row in chosen) / total if total else ""
                    else:
                        text, value = f"=COUNTIFS({criteria}{where})", len(chosen)
                    sheet.write_formula(down, across, text, self.style(kind), value)
            if field:
                shades = {"type": "2_color_scale", "min_color": "#ffffff", "max_color": "#84b9f3"}
                sheet.conditional_format(line + 1, 1, line + 4, 4, shades)
            line += 7

    def ledger(self) -> Table:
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
        return self.table("Головна книга", "Склад і головна книга", note, columns, self.figures.accounts)

    def differences(self) -> Table:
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
        return self.table("Розбіжності", "Причини розбіжностей", note, columns, rows)

    def finish(self, chart: Any, title: str, *, height: float) -> None:
        font = {"name": "Arial", "size": 9}
        chart.set_title({"name": title, "name_font": font | {"size": 12}, "overlay": False})
        chart.set_legend({"position": "bottom", "font": font})
        chart.set_chartarea({"border": {"none": True}})
        chart.set_size({"width": 860, "height": height})

    def write(self) -> None:
        summary = self.sheet(
            "Зведення",
            f"Lab Retail: {self.now}",
            f"{self.against.capitalize()}. Дані на {self.figures.read_at:%d.%m.%Y %H:%M}.",
        )
        margin = self.margin("category", "Маржа, категорії", "Що змінило маржу, за категоріями")
        self.margin("store", "Маржа, магазини", "Що змінило маржу, за магазинами")
        self.margin("item", "Маржа, товари", "Що змінило маржу, за товарами")
        classes = self.classes()
        self.matrix(classes)
        turnover = self.turnover()
        aged = self.aged("category", "Вік, категорії", "Вік запасів за категоріями")
        self.aged("store", "Вік, магазини", "Вік запасів за місцями")
        self.oldest()
        ledger = self.ledger()
        self.differences()
        self.summary(summary, margin, turnover, aged, ledger)
        self.book.close()

    def summary(self, sheet: Any, margin: Table, turnover: Table, aged: Table, ledger: Table) -> None:
        sheet.set_portrait()
        sheet.fit_to_pages(1, 1)
        sheet.set_column(0, 0, 40)
        sheet.set_column(1, 4, 20)
        line = 3
        for sentence in words.headlines(self.figures):
            sheet.merge_range(line, 0, line, 4, sentence, self.style("plain", "sentence"))
            sheet.set_row(line, 18 if len(sentence) < 105 else 32)
            line += 1
        line += 1
        for index, text in enumerate(("Показник", self.now, self.before, "Зміна", "Зміна, %")):
            sheet.write_string(line, index, text, self.style("number" if index else "text", "header"))
        nothing = Cell("", None)
        for label, kind, now, before in (
            ("Продажі без ПДВ", "money", margin.total("SalesNow"), margin.total("SalesBefore")),
            ("Маржа", "money", margin.total("MarginNow"), margin.total("MarginBefore")),
            ("Маржа, % продажів", "share", margin.total("ShareNow"), margin.total("ShareBefore")),
            (f"Запас на {self.last_day}", "money", aged.total("CostAmount"), nothing),
            ("Запасу вистачить на, днів", "decimal", turnover.total("Days"), nothing),
            (f"Товар, старший за {OLD_DAYS} днів", "money", aged.total("Old"), nothing),
            ("Частка старшого товару", "share", aged.total("OldShare"), nothing),
            ("Різниця складу з головною книгою", "money", ledger.total("Difference"), nothing),
        ):
            line += 1
            sheet.write_string(line, 0, label, self.style("text"))
            sheet.write_formula(line, 1, f"={now.reference}", self.style(kind, "bold"), now.value)
            if before is nothing:
                continue
            here, there = (xl_rowcol_to_cell(line, column) for column in (1, 2))
            sheet.write_formula(line, 2, f"={before.reference}", self.style(kind), before.value)
            # A month without sales has no margin in percent.
            change = now.value - before.value if before.value != "" else ""
            sheet.write_formula(line, 3, f'=IF({there}="","",{here}-{there})', self.style(kind), change)
            if kind == "money":
                growth = now.value / before.value - 1 if before.value else ""
                sheet.write_formula(line, 4, f'=IF({there}=0,"",{here}/{there}-1)', self.style("share"), growth)
        chart = self.book.add_chart({"type": "column"})
        first, last = (margin.column(field) for field in (next(iter(words.EFFECTS)), next(reversed(words.EFFECTS))))
        chart.add_series(
            {
                "name": "Вплив на маржу, грн",
                "categories": [margin.sheet, HEADER, first, HEADER, last],
                "values": [margin.sheet, TOTALS, first, TOTALS, last],
                "points": [{"fill": {"color": RED if margin.totals[field] < 0 else BLUE}} for field in words.EFFECTS],
                "data_labels": {"value": True, "num_format": "#,##0", "font": {"name": "Arial", "size": 9}},
                "gap": 80,
            }
        )
        self.finish(chart, f"Що змінило маржу: {self.now} {self.against}", height=320)
        chart.set_legend({"none": True})
        chart.set_x_axis({"label_position": "low", "num_font": {"name": "Arial", "size": 9}})
        chart.set_y_axis({"num_format": "#,##0", "major_gridlines": {"visible": True, "line": {"color": "#e7e7e7"}}})
        sheet.insert_chart(line + 2, 0, chart)
        self.contents(sheet, line + 20)

    def contents(self, sheet: Any, line: int) -> None:
        sheet.write_string(line, 0, "Аркуші", self.style("text", "bold"))
        for down, (name, what) in enumerate(
            {
                "Маржа, категорії": "що змінило маржу; так само за магазинами і товарами",
                "Товари": "класи ABC і XYZ кожного товару",
                "ABC-XYZ": "скільки продажів і запасів у кожному класі",
                "Обертання": "на скільки днів вистачить запасу",
                "Вік, категорії": "скільки часу товар у компанії; так само за місцями",
                "Давні запаси": "що лежить найдовше і хто продав би це краще",
                "Головна книга": "вартість складу проти залишків рахунків",
                "Розбіжності": "з чого складається різниця",
            }.items(),
            line + 1,
        ):
            sheet.write_url(down, 0, f"internal:'{name}'!A1", self.style("text", "link"), name)
            sheet.write_string(down, 1, what, self.style("text"))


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
