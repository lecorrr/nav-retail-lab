"""The month as one HTML file that needs nothing from outside: styles, script and figures are all in it."""

from __future__ import annotations

import base64
import hashlib
from collections.abc import Sequence
from decimal import Decimal
from pathlib import Path
from typing import Any

import jinja2
import words
from figures import GROUPS, OLD_DAYS, WEEKS, Figures, Row
from markupsafe import Markup

HERE = Path(__file__).parent
# The page has the items that matter most. The workbook has them all.
MOST_CHANGED, MOST_OF_A_CLASS, OLDEST = 100, 50, 100


def render(figures: Figures, note: str = "") -> str:
    """The note goes to the foot of the page, for readers who have nobody to ask."""
    environment = jinja2.Environment(
        loader=jinja2.FileSystemLoader(HERE),
        autoescape=True,
        undefined=jinja2.StrictUndefined,
        trim_blocks=True,
        lstrip_blocks=True,
    )
    environment.filters |= {
        "money": words.money,
        "number": words.number,
        "short": words.short,
        "percent": words.percent,
        "signed": words.signed,
        "day": words.day,
        "cause": words.cause,
        "plural": words.plural,
    }
    # The file is ours, and it is the only script that a browser will run on this page.
    script = (HERE / "page.js").read_text(encoding="utf-8")
    digest = base64.b64encode(hashlib.sha256(script.encode()).digest()).decode()
    return environment.get_template("page.html").render(
        f=figures,
        note=note,
        now=words.name(figures.now),
        before=words.name(figures.before),
        against=words.against(figures.before),
        headlines=words.headlines(figures),
        old_days=OLD_DAYS,
        weeks=WEEKS,
        ages=words.AGES,
        causes=words.CAUSES,
        effect_names=words.EFFECTS,
        effects=effects(figures),
        effect_notes=effect_notes(figures),
        margin={by: changes(figures.margin[by]) for by in GROUPS},
        items_in_all=len(figures.margin["item"]),
        matrix=matrix(figures.classes),
        classes=largest_of_each_class(figures.classes),
        most_of_a_class=MOST_OF_A_CLASS,
        categories={row["ItemCategoryCode"]: row["ItemCategoryName"] for row in figures.turnover},
        aged={by: [with_parts(row) for row in rows] for by, rows in figures.aged.items()},
        oldest=figures.oldest[:OLDEST],
        days_of_stock=days_of_stock(figures),
        style=Markup((HERE / "page.css").read_text(encoding="utf-8")),  # noqa: S704 - a file of ours
        script=Markup(script),  # noqa: S704 - and another
        script_digest=digest,
    )


def add(rows: Sequence[Row], *names: str) -> Decimal:
    return sum((row[name] for row in rows for name in names), Decimal(0))


def effects(figures: Figures) -> list[Row]:
    """The way from one margin to the other, with the length of each bar in percent of half the space."""
    amounts = {name: figures.total(name) for name in words.EFFECTS}
    longest = max(map(abs, amounts.values())) or 1
    return [
        {"name": words.EFFECTS[name], "field": name, "amount": amount, "length": 100 * abs(amount) / longest}
        for name, amount in amounts.items()
    ]


def effect_notes(figures: Figures) -> dict[str, str]:
    """What each effect means, in the words of a shopkeeper."""
    before = words.when(figures.before, figures.now)
    return {
        "PriceEffect": "за скільки продавали",
        "CostEffect": "за скільки купували",
        "QuantityEffect": "скільки штук продали",
        "NewGoods": f"чого {before} не продавали",
        "GoneGoods": f"що продавали тільки {before}",
    }


def changes(rows: Sequence[Row]) -> list[Row]:
    """Those that changed the most, up or down, with the length of their bars."""
    chosen = sorted(rows, key=lambda row: -abs(row["Change"]))[:MOST_CHANGED]
    longest = max((abs(row["Change"]) for row in chosen), default=0) or 1
    return [
        row
        | {
            "Length": 100 * abs(row["Change"]) / longest,
            "ShareNow": row["MarginNow"] / row["SalesNow"] if row["SalesNow"] else None,
        }
        for row in sorted(chosen, key=lambda row: row["Change"])
    ]


def matrix(classes: Sequence[Row]) -> list[list[Row]]:
    """Three rows for A, B and C with three cells each: how many items, and which share of the sales and the stock."""
    sales, stock = add(classes, "SalesAmount") or 1, add(classes, "StockValue") or 1
    lines: list[list[Row]] = []
    for abc in "ABC":
        line: list[Row] = []
        for xyz in "XYZ":
            chosen = [row for row in classes if (row["Abc"], row["Xyz"]) == (abc, xyz)]
            shares = {"sales": add(chosen, "SalesAmount") / sales, "stock": add(chosen, "StockValue") / stock}
            line.append({"abc": abc, "xyz": xyz, "items": len(chosen)} | shares)
        lines.append(line)
    longest = max(cell[name] for line in lines for cell in line for name in ("sales", "stock")) or 1
    for cell in (cell for line in lines for cell in line):
        cell |= {f"{name}_length": 100 * cell[name] / longest for name in ("sales", "stock")}
    return lines


def largest_of_each_class(classes: Sequence[Row]) -> list[Row]:
    """In the order of the report, but no more than so many of one class."""
    seen: dict[tuple[str, str], int] = {}
    chosen = []
    for row in classes:
        letters = row["Abc"], row["Xyz"]
        seen[letters] = seen.get(letters, 0) + 1
        if seen[letters] <= MOST_OF_A_CLASS:
            chosen.append(row)
    return chosen


def with_parts(row: Row) -> Row:
    whole = row["CostAmount"] or 1
    parts = [
        {"step": step, "name": name, "amount": row[field], "share": row[field] / whole}
        for step, (field, name) in enumerate(words.AGES.items(), 1)
    ]
    return row | {"Parts": parts, "Old": row["UpTo365Days"] + row["Older"]}


def days_of_stock(figures: Figures) -> Any:
    sold = add(figures.turnover, "CostOfGoodsSold")
    return add(figures.turnover, "AverageValue") / sold * figures.now.days if sold else None
