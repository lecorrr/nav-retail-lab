"""The month as a page: its figures, what it leaves out, and that it is safe to open."""

from __future__ import annotations

import base64
import dataclasses
import hashlib
import re
from html.parser import HTMLParser

import page
import pytest
from figures import Month
from made_up_month import item, made_up_month, margin, whole

NAMES = ("Diapers", "Food", "Toys")


class Reader(HTMLParser):
    """What a page has: its text without scripts and styles, its elements with their attributes, and the script."""

    def __init__(self, text: str) -> None:
        super().__init__()
        self.words: list[str] = []
        self.elements: list[tuple[str, dict[str, str | None]]] = []
        self.script = ""
        self.inside = ""
        self.feed(text)

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        self.elements.append((tag, dict(attrs)))
        self.inside = tag if tag in ("script", "style") else ""

    def handle_endtag(self, tag: str) -> None:
        self.inside = ""

    def handle_data(self, data: str) -> None:
        if self.inside == "script":
            self.script += data
        elif not self.inside and data.strip():
            self.words.append(" ".join(data.split()))

    def after(self, word: str, count: int) -> list[str]:
        """What follows a text on the page."""
        start = self.words.index(word) + 1
        return self.words[start : start + count]

    def lengths(self, *kinds: str) -> list[float]:
        """The bars of these kinds, each in percent of the longest."""
        styles = [attributes.get("style") for _, attributes in self.elements if attributes.get("class") in kinds]
        return [float(re.findall(r"[\d.]+", style)[-1]) for style in styles if style]


def test_what_is_at_the_top() -> None:
    shown = Reader(page.render(made_up_month()))
    assert shown.words[1:4] == ["Lab Retail", "Листопад 2026", "проти жовтня 2026"]
    assert shown.after("Продажі без ПДВ", 2) == ["13 тис.", "+0,6 %"]
    assert shown.after("Маржа від продажів", 2) == ["25,0 %", "0,0 в. п."]
    assert shown.after("Запас на 30.11.2026", 2) == ["1 000", "днів запасу: 15"]
    assert shown.after("Старше 180 днів", 2) == ["100", "10,0 % запасу"]
    assert shown.after("Склад мінус головна книга", 2) == ["102", "рахунків з різницею: 1"]


def test_a_note_at_the_foot() -> None:
    plain, noted = (
        page.render(made_up_month(), note) for note in ("", "Made up, <b>all of it</b>: https://example.org")
    )
    links = [attributes for tag, attributes in Reader(noted).elements if tag == "a"]
    assert [link["href"] for link in links] == ["https://example.org"]
    assert "Made up, <b>all of it</b>:" in Reader(noted).words
    assert "<a " not in plain


def test_the_way_from_one_margin_to_the_other() -> None:
    shown = Reader(page.render(made_up_month()))
    # Each effect in percent of the largest. Then the changes of the three categories, of which one has not changed.
    assert shown.lengths("up", "down")[:7] == [68.06, 20.83, 100, 4.17, 12.5, 96.67, 100]
    assert shown.after("Diapers", 4) == ["1 280", "320", "25,0 %", "−580"]


def test_the_classes_and_their_shares() -> None:
    shown = Reader(page.render(made_up_month()))
    assert shown.after("товар AX", 2) == ["80,0 % продажів", "10,0 % запасів"]
    assert shown.after("товар BZ", 2) == ["20,0 % продажів", "80,0 % запасів"]
    assert shown.after("товарів AY", 2) == ["0,0 % продажів", "0,0 % запасів"]
    # Sales and stock of AX, and of BZ, the sixth of nine.
    assert (shown.lengths("sales")[0], shown.lengths("stock")[0]) == (100, 12.5)
    assert (shown.lengths("sales")[5], shown.lengths("stock")[5]) == (25, 100)


def test_how_old_the_stock_is() -> None:
    shown = Reader(page.render(made_up_month()))
    tips = [attributes["data-tip"] for tag, attributes in shown.elements if attributes.get("class") == "ages"]
    assert (tips[1] or "").split("\n")[2:4] == [
        "91–180: 11,1\N{NO-BREAK SPACE}%, 100",
        "181–365: 8,3\N{NO-BREAK SPACE}%, 75",
    ]
    # Food has two ages. Toys have all five.
    assert shown.lengths(*(f"age-{step}" for step in range(1, 6)))[:7] == [
        0.6,
        0.4,
        0.4889,
        0.2889,
        0.1111,
        0.0833,
        0.0278,
    ]


def test_the_first_month_has_nothing_to_be_compared_with() -> None:
    first = dataclasses.replace(
        made_up_month(),
        before=whole(Month(2025, 10)),
        margin={by: [margin("Toys", 0, 0, 0, 0, 600, 0)] for by in ("category", "store", "item")},
    )
    shown = Reader(page.render(first))
    assert "Маржа 600 грн. У жовтні 2025 року продажів не було." in shown.words
    assert shown.after("Маржа від продажів", 2) == ["25,0 %", "Запас на 30.11.2026"]
    # One bar for the new goods, and one in each of the three tables.
    assert shown.lengths("up", "down") == [100] * 4


def test_the_page_says_when_it_leaves_something_out() -> None:
    items = [item(f"Item {number}", "CZ", 1000 - number, 1) for number in range(60)]
    changes = [margin(f"Item {number}", 900, -number, 0, 0, 0, 0) for number in range(130)]
    month = made_up_month()
    shown = Reader(page.render(dataclasses.replace(month, classes=items, margin=month.margin | {"item": changes})))
    assert "З 130 товарів тут 100, що змінились найбільше. Усі є в книзі Excel." in shown.words
    assert "Від кожного класу тут до 50 товарів. Усі 60 є в книзі Excel." in shown.words
    assert shown.words.count("Item 49") == 2  # in both lists
    assert shown.words.count("Item 50") == 1  # number 51 of its class, but it lost more than most
    assert shown.words.count("Item 7") == 1  # lost less than a hundred others


@pytest.mark.parametrize("name", ["<script>alert(1)</script>", '"><img src=x onerror=alert(1)>', "{{ 7 * 7 }}"])
def test_a_name_that_looks_like_html_is_text(name: str) -> None:
    """Names come from the item card, where anybody may have typed anything."""
    changes = [margin(name, 900, -500, -100, 20, 0, 0)]
    month = dataclasses.replace(
        made_up_month(),
        classes=[item(name, "AX", 800, 100)],
        margin={by: changes for by in ("category", "store", "item")},
    )
    shown = Reader(page.render(month))
    assert name in shown.words
    assert {tag: [found for found, _ in shown.elements].count(tag) for tag in ("img", "script")} == {
        "img": 0,
        "script": 1,
    }


def test_the_page_needs_nothing_from_outside_and_runs_only_its_own_script() -> None:
    text = page.render(made_up_month())
    shown = Reader(text)
    policy = next(attributes["content"] for _, attributes in shown.elements if "http-equiv" in attributes)
    digest = base64.b64encode(hashlib.sha256(shown.script.encode()).digest()).decode()
    assert policy == f"default-src 'none'; style-src 'unsafe-inline'; script-src 'sha256-{digest}'"
    names = {name for _, attributes in shown.elements for name in attributes}
    assert not names & {"src", "href", "action"}
    assert not {name for name in names if name.startswith("on")}
    assert not re.search(r"https?:|url\(|@import", text)
