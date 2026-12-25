"""Ukrainian words and numbers, the same in the workbook and on the page."""

from __future__ import annotations

import datetime as dt
from decimal import Decimal

from figures import OLD_DAYS, Figures, Period, Row

type Number = float | Decimal

NO_BREAK = "\N{NO-BREAK SPACE}"
MINUS = "\N{MINUS SIGN}"
MONTHS = (
    "січень", "лютий", "березень", "квітень", "травень", "червень", "липень", "серпень", "вересень", "жовтень",
    "листопад", "грудень",
)  # fmt: skip
OF_MONTHS = (
    "січня", "лютого", "березня", "квітня", "травня", "червня", "липня", "серпня", "вересня", "жовтня", "листопада",
    "грудня",
)  # fmt: skip
IN_MONTHS = (
    "січні", "лютому", "березні", "квітні", "травні", "червні", "липні", "серпні", "вересні", "жовтні", "листопаді",
    "грудні",
)  # fmt: skip

# What the database calls it, and what a reader does.
EFFECTS = {
    "PriceEffect": "Ціни",
    "CostEffect": "Собівартість",
    "QuantityEffect": "Кількість",
    "NewGoods": "З’явились у продажу",
    "GoneGoods": "Зникли з продажу",
}
AGES = {
    "UpTo30Days": "до 30 днів",
    "UpTo90Days": "31–90",
    "UpTo180Days": "91–180",
    "UpTo365Days": "181–365",
    "Older": "понад рік",
}
CAUSES = {
    "NotPosted": "Ще не проведено",
    "OtherDay": "Проведено іншим днем",
    "OtherAccount": "На іншому рахунку",
    "PostedDirectly": "Проведено вручну",
    "Broken": "Книги суперечать одна одній",
}


def number(value: Number, digits: int = 0) -> str:
    """1 234 567,89"""
    text = f"{value:,.{digits}f}"
    if text.startswith("-"):
        text = MINUS + text[1:] if text.strip("-0.") else text[1:]
    return text.replace(",", NO_BREAK).replace(".", ",")


def money(value: Number) -> str:
    return number(value, 2)


def short(value: Number) -> str:
    """5,55 млн, 210 тис. or 8 640: what one can take in at a glance."""
    size = abs(float(value))
    if size < 10_000:
        return number(value)
    if size < 1_000_000:
        return f"{number(float(value) / 1_000)}{NO_BREAK}тис."
    return f"{number(float(value) / 1_000_000, 2 if size < 10_000_000 else 1)}{NO_BREAK}млн"


def percent(share: Number, digits: int = 1) -> str:
    """0.266 is 26,6 %."""
    return f"{number(share * 100, digits)}{NO_BREAK}%"


def signed(text: str) -> str:
    """The same with a plus, unless it has a minus or is nothing."""
    return text if text.startswith(MINUS) or not text.strip("0,% \N{NO-BREAK SPACE}") else f"+{text}"


def day(date: dt.date) -> str:
    return f"{date:%d.%m.%Y}"


def first_days(period: Period) -> str:
    """1–20 грудня"""
    days = f"1–{period.days}" if period.days > 1 else "1"
    return f"{days}{NO_BREAK}{OF_MONTHS[period.month.number - 1]}"


def name(period: Period) -> str:
    """листопад 2026, or 1–20 грудня 2026 while the month is not over."""
    return f"{MONTHS[period.month.number - 1] if period.is_whole else first_days(period)} {period.month.year}"


def against(period: Period) -> str:
    """проти жовтня 2026"""
    return f"проти {OF_MONTHS[period.month.number - 1] if period.is_whole else first_days(period)} {period.month.year}"


def when(period: Period, seen_from: Period) -> str:
    """у жовтні, у листопаді 2025 року or 1–20 листопада"""
    name = f"у {IN_MONTHS[period.month.number - 1]}" if period.is_whole else first_days(period)
    return name + other_year(period, seen_from)


def than(period: Period, seen_from: Period) -> str:
    """What comes after more or less: у жовтні or за стільки ж днів листопада"""
    if period.is_whole:
        return when(period, seen_from)
    return f"за стільки ж днів {OF_MONTHS[period.month.number - 1]}{other_year(period, seen_from)}"


def other_year(period: Period, seen_from: Period) -> str:
    return "" if period.month.year == seen_from.month.year else f" {period.month.year} року"


def explain(row: Row) -> tuple[str, Decimal]:
    """What did the most of a change in margin, in the direction that it went."""
    name = max(EFFECTS, key=lambda effect: row[effect] * (1 if row["Change"] > 0 else -1))
    return EFFECTS[name].lower(), row[name]


def cause(name: str) -> str:
    """posted directly, as rpt.LedgerDifferences has it, is PostedDirectly in rpt.StockAgainstLedger."""
    return CAUSES[name.title().replace(" ", "")]


def plural(count: int, one: str, few: str, many: str) -> str:
    """1 товар, 43 товари, 5 товарів."""
    if count % 10 == 1 and count % 100 != 11:
        return one
    return few if count % 10 in (2, 3, 4) and count % 100 not in (12, 13, 14) else many


def headlines(figures: Figures) -> list[str]:
    """The month in a few sentences. A line never ends between a number and its unit."""
    sentences = [*margin_sentences(figures), stock_sentence(figures), ledger_sentence(figures)]
    return [sentence.replace(" грн", f"{NO_BREAK}грн") for sentence in sentences]


def margin_sentences(figures: Figures) -> list[str]:
    now, change = figures.total("MarginNow"), figures.total("Change")
    if not figures.total("SalesBefore"):
        return [f"Маржа {short(now)} грн. {when(figures.before, figures.now).capitalize()} продажів не було."]
    compared = than(figures.before, figures.now)
    if not change:
        return [f"Маржа {short(now)} грн, така сама, як {compared}."]
    more = "більше" if change > 0 else "менше"
    sentences = [f"Маржа {short(now)} грн, на {short(abs(change))} {more}, ніж {compared}."]
    categories = sorted(figures.margin["category"], key=lambda row: row["Change"])
    for row, verb in ((categories[0], "втратила"), (categories[-1], "додала")):
        if row["Change"] and (row["Change"] < 0) == (verb == "втратила"):
            reason, amount = explain(row)
            sentences.append(
                f"Найбільше {verb} категорія «{row['Name']}»: {short(abs(row['Change']))} грн."
                f" Головна причина: {reason}, {short(abs(amount))} грн."
            )
    return sentences


def stock_sentence(figures: Figures) -> str:
    rows = figures.aged["category"]
    value = sum(row["CostAmount"] for row in rows)
    old = sum(row["UpTo365Days"] + row["Older"] for row in rows)
    in_stock = f"На {day(figures.now.last)} є товару на {short(value)} грн"
    if not old:
        return f"{in_stock}, і весь він свіжіший за {OLD_DAYS} днів."
    return f"{in_stock}. Понад {OLD_DAYS} днів лежить товар на {short(old)} грн, це {percent(old / value)}."


def ledger_sentence(figures: Figures) -> str:
    accounts = [row for row in figures.accounts if row["Difference"]]
    if not accounts:
        return "Склад і головна книга збігаються до копійки."
    total: Decimal = sum((row["Difference"] for row in accounts), Decimal(0))
    worst = max(accounts, key=lambda row: abs(row["Difference"]))
    cause = max(CAUSES, key=lambda name: worst[name] * (1 if worst["Difference"] > 0 else -1))
    where = f"на рахунку {worst['AccountNo']}" if worst["AccountNo"] else "в товарах без рахунку"
    whole = (
        f"Головна книга показує на {short(abs(total))} грн {'менше' if total > 0 else 'більше'}, ніж є на складі."
        if total
        else "Разом склад і головна книга збігаються, а окремі рахунки ні."
    )
    return (
        f"{whole} Найбільша розбіжність {where}: {short(abs(worst['Difference']))} грн."
        f" Головна причина: {CAUSES[cause].lower()}."
    )
