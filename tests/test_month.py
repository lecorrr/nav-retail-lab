"""What `make month` reads, for which days, and how it is said in a few sentences."""

from __future__ import annotations

import dataclasses
import datetime as dt
from decimal import Decimal
from pathlib import Path
from typing import Any

import month as program
import openpyxl
import pytest
import words
from conftest import COMPANY_DB, Company, Database, Row
from figures import Figures, Month, NothingSold, Period, periods, read
from made_up_month import NOVEMBER, OCTOBER, account, aged, made_up_month, margin, whole
from openpyxl.worksheet.worksheet import Worksheet

SHOP_VIEWS = ("category", "store", "item")


# The days


def test_months_go_over_the_turn_of_a_year() -> None:
    january = Month.parse("2027-01")
    assert (january.first, january.last, str(january.before)) == (dt.date(2027, 1, 1), dt.date(2027, 1, 31), "2026-12")
    assert Month(2028, 2).last == dt.date(2028, 2, 29)
    assert Month(2026, 2).before == Month(2026, 1)


def test_the_first_days_of_a_month_are_compared_with_as_many_of_the_other() -> None:
    now, before = periods(Month(2026, 12), NOVEMBER, dt.date(2026, 12, 20))
    assert (now.first, now.last) == (dt.date(2026, 12, 1), dt.date(2026, 12, 20))
    assert (before.first, before.last) == (dt.date(2026, 11, 1), dt.date(2026, 11, 20))


@pytest.mark.parametrize(
    ("last_sale", "days", "days_before"),
    [
        (dt.date(2026, 3, 1), 1, 1),
        (dt.date(2026, 3, 30), 30, 28),  # February has no more
        (dt.date(2026, 3, 31), 31, 28),
        (dt.date(2026, 7, 15), 31, 28),
    ],
)
def test_the_periods_of_march(last_sale: dt.date, days: int, days_before: int) -> None:
    now, before = periods(Month(2026, 3), Month(2026, 2), last_sale)
    assert (now.days, before.days, now.is_whole) == (days, days_before, days == 31)


@pytest.mark.parametrize("last_sale", [None, dt.date(2026, 2, 28)])
def test_there_is_no_report_on_a_month_ahead(last_sale: dt.date | None) -> None:
    with pytest.raises(NothingSold):
        periods(Month(2026, 3), Month(2026, 2), last_sale)


# The reports


def test_every_figure_is_from_the_same_moment(company: Company, db: Database, second_connection: Database) -> None:
    """A sale is posted right after the first report. None of the reports may have it, and those of the next run do."""
    company.insert("Location", {"Code": "S001"})
    db.run("EXEC sim.CreateAccounts")
    company.post("S001", 10, NOVEMBER.first)
    company.post("S001", -2, NOVEMBER.last, sales=50)

    def ask(statement: str, *values: Any) -> list[Row]:
        answer = second_connection.rows(statement, *values)
        if statement.startswith("EXEC rpt.MarginChange") and values[-1] == "category":
            company.post("S001", -5, NOVEMBER.last, sales=125)
        return answer

    def stock(figures: Figures) -> list[Decimal]:
        return [
            sum((row["CostAmount"] for row in figures.aged["store"]), Decimal(0)),
            sum((row["StockValue"] for row in figures.accounts), Decimal(0)),
            sum((row["StockValue"] for row in figures.classes), Decimal(0)),
        ]

    before = read(ask, NOVEMBER, OCTOBER)
    assert stock(before) == [80, 80, 80]
    assert [before.margin[by][0]["SalesNow"] for by in SHOP_VIEWS] == [50, 50, 50]
    after = read(second_connection.rows, NOVEMBER, OCTOBER)
    assert stock(after) == [30, 30, 30]
    assert [after.margin[by][0]["SalesNow"] for by in SHOP_VIEWS] == [175, 175, 175]


def test_stock_and_classes_are_those_of_the_last_day_with_sales(company: Company, db: Database) -> None:
    """A delivery that is dated after the last sale belongs to days that nobody has sold on yet."""
    company.insert("Location", {"Code": "S001"})
    db.run("EXEC sim.CreateAccounts")
    company.post("S001", 10, OCTOBER.first)
    company.post("S001", -2, NOVEMBER.first, sales=50)
    company.post("S001", 7, NOVEMBER.first + dt.timedelta(days=3))
    figures = read(db.rows, NOVEMBER, OCTOBER)
    assert (figures.now.last, figures.before.last) == (NOVEMBER.first, OCTOBER.first)
    assert [row["CostAmount"] for row in figures.aged["store"]] == [80]
    assert [row["StockValue"] for row in figures.classes] == [80]


# The words


def plain(text: str) -> str:
    return text.replace(words.NO_BREAK, " ")


@pytest.mark.parametrize(
    ("period", "names"),
    [
        (whole(OCTOBER), ["жовтень 2026", "проти жовтня 2026", "у жовтні", "у жовтні"]),
        (
            whole(Month(2025, 11)),
            ["листопад 2025", "проти листопада 2025", "у листопаді 2025 року", "у листопаді 2025 року"],
        ),
        (
            Period(OCTOBER, dt.date(2026, 10, 20)),
            ["1–20 жовтня 2026", "проти 1–20 жовтня 2026", "1–20 жовтня", "за стільки ж днів жовтня"],
        ),
        (
            Period(OCTOBER, OCTOBER.first),
            ["1 жовтня 2026", "проти 1 жовтня 2026", "1 жовтня", "за стільки ж днів жовтня"],
        ),
    ],
)
def test_a_period_has_a_name_for_every_sentence(period: Period, names: list[str]) -> None:
    seen_from = whole(NOVEMBER)
    texts = (words.name(period), words.against(period), words.when(period, seen_from), words.than(period, seen_from))
    assert [plain(text) for text in texts] == names


@pytest.mark.parametrize(
    ("value", "text"),
    [
        (0, "0"),
        (Decimal("-0.4"), "0"),
        (9_999, "9 999"),
        (-10_000, "−10 тис."),
        (226_343, "226 тис."),
        (1_000_000, "1,00 млн"),
        (5_348_435, "5,35 млн"),
        (10_000_000, "10,0 млн"),
        (Decimal("30643784.62"), "30,6 млн"),
    ],
)
def test_a_large_number_is_short(value: Decimal, text: str) -> None:
    assert plain(words.short(value)) == text


def test_numbers_look_as_they_do_in_ukraine() -> None:
    assert plain(words.money(Decimal("-1234567.891"))) == "−1 234 567,89"
    assert [plain(words.percent(share)) for share in (Decimal("0.266"), 0)] == ["26,6 %", "0,0 %"]
    assert [words.signed(text) for text in ("5", "−5", "0,0", "10 000")] == ["+5", "−5", "0,0", "+10 000"]


@pytest.mark.parametrize(
    ("word", "counts"),
    [("товар", (1, 21, 101)), ("товари", (2, 4, 43)), ("товарів", (0, 5, 11, 12, 14, 111, 112, 113, 114))],
)
def test_the_word_goes_with_the_number(word: str, counts: tuple[int, ...]) -> None:
    assert {words.plural(count, "товар", "товари", "товарів") for count in counts} == {word}


def test_the_month_in_sentences() -> None:
    assert [plain(sentence) for sentence in words.headlines(made_up_month())] == [
        "Маржа 3 220 грн, на 20 більше, ніж у жовтні.",
        "Найбільше втратила категорія «Diapers»: 580 грн. Головна причина: ціни, 500 грн.",
        "Найбільше додала категорія «Toys»: 600 грн. Головна причина: кількість, 700 грн.",
        "На 30.11.2026 є товару на 1 000 грн. Понад 180 днів лежить товар на 100 грн, це 10,0 %.",
        "Головна книга показує на 102 грн менше, ніж є на складі. Найбільша розбіжність на рахунку 282: 102 грн."
        " Головна причина: проведено іншим днем.",
    ]


def test_a_month_in_which_nothing_got_better() -> None:
    changes = [margin("Diapers", 900, -500, -100, 20, 0, 0), margin("Toys", 2000, 0, 0, -30, 0, 0)]
    month = dataclasses.replace(made_up_month(), margin={"category": changes})
    assert [plain(sentence) for sentence in words.margin_sentences(month)] == [
        "Маржа 2 290 грн, на 610 менше, ніж у жовтні.",
        "Найбільше втратила категорія «Diapers»: 580 грн. Головна причина: ціни, 500 грн.",
    ]


def test_a_month_with_nothing_to_complain_about() -> None:
    quiet = dataclasses.replace(
        made_up_month(),
        before=whole(Month(2025, 11)),
        margin={"category": [margin("Toys", 900, 0, 0, 0, 0, 0)]},
        aged={"category": [aged("Toys", 500, 0, 0, 0, 0)]},
        accounts=[account("281", 500, 0, 0, 0, 0, 0)],
    )
    assert [plain(sentence) for sentence in words.headlines(quiet)] == [
        "Маржа 900 грн, така сама, як у листопаді 2025 року.",
        "На 30.11.2026 є товару на 500 грн, і весь він свіжіший за 180 днів.",
        "Склад і головна книга збігаються до копійки.",
    ]


@pytest.mark.parametrize(
    ("on_282", "beginning"),
    [
        (70, "Разом склад і головна книга збігаються, а окремі рахунки ні."),
        (30, "Головна книга показує на 40 грн більше, ніж є на складі. Найбільша розбіжність на рахунку 281: 70 грн."),
    ],
)
def test_cost_on_another_account(on_282: int, beginning: str) -> None:
    accounts = [account("281", 500, 0, 0, -70, 0, 0), account("282", 500, 0, 0, on_282, 0, 0)]
    sentence = plain(words.ledger_sentence(dataclasses.replace(made_up_month(), accounts=accounts)))
    assert sentence.startswith(beginning)
    assert sentence.endswith("Головна причина: на іншому рахунку.")


# The program


def column(sheet: Worksheet, name: str) -> list[Any]:
    """The cells under a heading, without the total."""
    [index] = [cell.column for cell in sheet[5] if cell.value == name]
    return [row[0].value for row in sheet.iter_rows(min_row=6, min_col=index, max_col=index)]


def test_the_files_have_the_figures_of_the_reports(
    tiny: Database, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("NAVLAB_DATABASE", COMPANY_DB)
    assert program.main(["2026-11", "--folder", str(tmp_path)]) == 0
    stores = tiny.rows("EXEC rpt.MarginChange '20261101', '20261130', @By = 'store'")
    accounts = tiny.rows("EXEC rpt.StockAgainstLedger '20261130'")
    stock = float(sum(row["StockValue"] for row in accounts))

    book = openpyxl.load_workbook(tmp_path / "2026-11.xlsx", data_only=True)
    assert column(book["Маржа, магазини"], "Маржа, листопад 2026") == [float(row["MarginNow"]) for row in stores]
    for sheet, name in (("Вік, категорії", "Вартість"), ("Вік, магазини", "Вартість"), ("Головна книга", "На складі")):
        assert sum(column(book[sheet], name)) == pytest.approx(stock)
    assert column(book["Головна книга"], "Не пояснено") == [0, 0, 0]

    page = (tmp_path / "2026-11.html").read_text(encoding="utf-8")
    assert words.money(sum(row["MarginNow"] for row in stores)) in page
    assert words.money(sum(row["Difference"] for row in accounts)) in page


@pytest.mark.parametrize("month", ["2025-11", "2027-01"])
def test_a_month_without_sales(
    tiny: Database, month: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    """The month before the company opened, and one that is still ahead."""
    monkeypatch.setenv("NAVLAB_DATABASE", COMPANY_DB)
    assert program.main([month, "--folder", str(tmp_path)]) == 1
    assert f"Nothing was sold in {month}" in capsys.readouterr().err
    assert not list(tmp_path.iterdir())


@pytest.mark.parametrize("text", ["2026-13", "11.2026", "2026-1", "листопад"])
def test_what_is_not_a_month_is_refused(text: str, capsys: pytest.CaptureFixture[str]) -> None:
    with pytest.raises(SystemExit):
        program.main([text])
    assert "Write it as 2026-11" in capsys.readouterr().err
