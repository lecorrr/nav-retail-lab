"""The month as one HTML file that needs nothing from outside: styles, script and figures are all in it."""

from __future__ import annotations

import base64
import hashlib
from collections.abc import Sequence
from pathlib import Path

import jinja2
import words
from figures import GROUPS, Figures, Row
from markupsafe import Markup

HERE = Path(__file__).parent
# The page has the items that matter most. The workbook has them all.
MOST_CHANGED = 100


def render(figures: Figures) -> str:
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
    }
    # The file is ours, and it is the only script that a browser will run on this page.
    script = (HERE / "page.js").read_text(encoding="utf-8")
    digest = base64.b64encode(hashlib.sha256(script.encode()).digest()).decode()
    return environment.get_template("page.html").render(
        f=figures,
        now=words.name(figures.now),
        before=words.name(figures.before),
        against=words.against(figures.before),
        headlines=words.headlines(figures),
        effect_names=words.EFFECTS,
        effects=effects(figures),
        effect_notes=effect_notes(figures),
        margin={by: changes(figures.margin[by]) for by in GROUPS},
        items_in_all=len(figures.margin["item"]),
        style=Markup((HERE / "page.css").read_text(encoding="utf-8")),  # noqa: S704 - a file of ours
        script=Markup(script),  # noqa: S704 - and another
        script_digest=digest,
    )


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
