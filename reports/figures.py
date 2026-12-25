"""The figures of a month, as the reports in the database give them."""

from __future__ import annotations

import calendar
import datetime as dt
import re
from collections.abc import Callable
from dataclasses import dataclass
from typing import Any
from zoneinfo import ZoneInfo

type Row = dict[str, Any]
type Ask = Callable[..., list[Row]]  # a statement and its values

KYIV = ZoneInfo("Europe/Kyiv")
GROUPS = ("category", "store", "item")
WEEKS = 26  # for ABC and XYZ
OLD_DAYS = 180


@dataclass(frozen=True, order=True)
class Month:
    year: int
    number: int

    @classmethod
    def parse(cls, text: str) -> Month:
        if not (match := re.fullmatch(r"(20\d\d)-(0[1-9]|1[0-2])", text)):
            raise ValueError(f"{text!r} is not a month. Write it as 2026-11.")
        return cls(int(match[1]), int(match[2]))

    @property
    def first(self) -> dt.date:
        return dt.date(self.year, self.number, 1)

    @property
    def last(self) -> dt.date:
        return dt.date(self.year, self.number, calendar.monthrange(self.year, self.number)[1])

    @property
    def before(self) -> Month:
        return Month(self.year, self.number - 1) if self.number > 1 else Month(self.year - 1, 12)

    def __str__(self) -> str:
        return f"{self.year}-{self.number:02}"


@dataclass(frozen=True)
class Period:
    """A month, or its first days while it is not over."""

    month: Month
    last: dt.date

    @property
    def first(self) -> dt.date:
        return self.month.first

    @property
    def days(self) -> int:
        return self.last.day

    @property
    def is_whole(self) -> bool:
        return self.last == self.month.last


class NothingSold(Exception):
    """The month is ahead, or the company did not trade yet."""


@dataclass(frozen=True)
class Figures:
    now: Period
    before: Period
    read_at: dt.datetime
    margin: dict[str, list[Row]]  # by category, store and item: this period against the other one
    turnover: list[Row]  # by category: average stock, and what was sold from it
    classes: list[Row]  # every item with its letters
    aged: dict[str, list[Row]]  # by category and store: the stock by its age
    oldest: list[Row]  # the goods that are older than OLD_DAYS
    accounts: list[Row]  # stock value against the general ledger
    differences: list[Row]  # what makes them differ

    def total(self, name: str) -> Any:
        """A column of the margin report, added up."""
        return sum(row[name] for row in self.margin["category"])


def read(ask: Ask, month: Month, compared_with: Month) -> Figures:
    """Asks for everything in one snapshot. What is posted in the meantime is in none of the figures, so that a sheet
    never contradicts the next one."""
    ask("SET TRANSACTION ISOLATION LEVEL SNAPSHOT")
    ask("BEGIN TRANSACTION")
    try:
        now, before = periods(month, compared_with, ask("EXEC rpt.LastDayOfSales")[0]["LastDay"])
        days = (now.first, now.last, before.first, before.last)
        margin = {
            by: ask("EXEC rpt.MarginChange %s, %s, @BeforeFromDate = %s, @BeforeToDate = %s, @By = %s", *days, by)
            for by in GROUPS
        }
        if not any(row["SalesNow"] for row in margin["category"]):
            raise NothingSold(month)
        aged = ask("EXEC rpt.AgedStock %s", now.last)
        return Figures(
            now=now,
            before=before,
            read_at=dt.datetime.now(KYIV),
            margin=margin,
            turnover=ask("EXEC rpt.StockTurnover %s, %s", now.first, now.last),
            classes=ask("EXEC rpt.AbcXyz %s, @Weeks = %s", now.last, WEEKS),
            aged={by: [row for row in aged if row["GroupedBy"] == by] for by in ("category", "store")},
            oldest=ask("EXEC rpt.OldestStock %s, @OlderThan = %s", now.last, OLD_DAYS),
            accounts=ask("EXEC rpt.StockAgainstLedger %s", now.last),
            differences=ask("EXEC rpt.LedgerDifferences %s", now.last),
        )
    finally:
        ask("IF @@TRANCOUNT > 0 COMMIT")


def periods(month: Month, compared_with: Month, last_sale: dt.date | None) -> tuple[Period, Period]:
    """Both months. While the month is not over, its first days against as many days of the other one."""
    if last_sale is None or last_sale < month.first:
        raise NothingSold(month)
    now = Period(month, min(month.last, last_sale))
    if now.is_whole:
        return now, Period(compared_with, compared_with.last)
    as_many_days = compared_with.first + dt.timedelta(days=now.days - 1)
    return now, Period(compared_with, min(compared_with.last, as_many_days))
