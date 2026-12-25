"""The first minute of a sale: many customers want the last pieces of a few items.

This is a web shop reduced to its orders. It signs in as the web shop does, sees no table and calls the shop's own
procedures. In the end every piece has to be promised to one customer or still be there.
"""

from __future__ import annotations

import argparse
import json
import os
import random
import statistics
import sys
import time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from threading import local
from typing import Any

import pymssql

type Row = dict[str, Any]
type Basket = dict[str, int]

GOT_IT = "got their order"
TOO_SLOW = "were a moment too late: the goods went while they were ordering"
SOLD_OUT = "found too few left when they looked"


class Shop:
    """One of the shop's connections."""

    def __init__(self) -> None:
        self.connection = pymssql.connect(
            server=os.environ.get("NAVLAB_HOST", "127.0.0.1"),
            port=os.environ.get("NAVLAB_PORT", "14330"),
            user="nav_webshop",
            password=os.environ["NAV_WEBSHOP_PASSWORD"],
            database=os.environ.get("NAVLAB_DATABASE", "nav_lab"),
            autocommit=True,
            login_timeout=10,
            timeout=60,
        )

    def call(self, procedure: str, *values: str) -> list[Row]:
        with self.connection.cursor(as_dict=True) as cursor:
            cursor.execute(f"EXEC web.{procedure} {', '.join(['%s'] * len(values))}", values)
            return list(cursor.fetchall()) if cursor.description else []

    def quote(self, place: str, basket: Basket, order_no: str = "") -> list[Row]:
        return self.call("QuoteOrder", order(order_no, place, [line(*item) for item in basket.items()]))

    def left(self, place: str, items: list[str]) -> Basket:
        """How many pieces of each item can still be ordered."""
        return {row["ItemNo"]: row["AvailableQty"] for row in self.quote(place, dict.fromkeys(items, 1))}


def order(order_no: str, place: str, lines: list[Row]) -> str:
    """An order as web.PlaceOrder takes it. Amounts go as text, so that no kopeck is lost on the way."""
    message = {"orderNo": order_no, "customerNo": "WEB", "locationCode": place, "lines": lines}
    return json.dumps(message, default=str)


def line(item: str, quantity: int, amount: object = None) -> Row:
    return {"itemNo": item, "quantity": quantity, "amount": amount}


@dataclass(frozen=True)
class Visit:
    order_no: str
    basket: Basket
    outcome: str
    seconds: dict[str, float]


def visit(shop: Shop, order_no: str, place: str, basket: Basket) -> Visit:
    """A customer looks what his basket costs and whether it is there, and then orders it."""
    started = time.perf_counter()
    quoted = shop.quote(place, basket)
    seconds = {"quote": time.perf_counter() - started}
    if any(row["Outcome"] != "ok" for row in quoted):
        return Visit(order_no, basket, SOLD_OUT, seconds)
    lines = [line(row["ItemNo"], row["Quantity"], row["LineAmount"]) for row in quoted]
    started = time.perf_counter()
    placed = shop.call("PlaceOrder", order(order_no, place, lines))
    seconds["order"] = time.perf_counter() - started
    return Visit(order_no, basket, GOT_IT if placed[0]["Status"] == "Open" else TOO_SLOW, seconds)


def crowd(customers: int, items: list[str], luck: random.Random) -> list[Basket]:
    """One or two items for each customer, and now and then two pieces of one."""
    return [
        {item: luck.choice((1, 1, 1, 2)) for item in luck.sample(items, k=min(luck.choice((1, 1, 2)), len(items)))}
        for _ in range(customers)
    ]


def rush(place: str, baskets: list[Basket], at_once: int) -> list[Visit]:
    """All of them at the same moment, as far as the shop has connections."""
    desk = local()

    def sit_down() -> None:
        desk.shop = Shop()

    prefix = f"RUSH-{time.time_ns() // 1_000_000}"
    with ThreadPoolExecutor(at_once, initializer=sit_down) as pool:
        visits = [
            pool.submit(lambda number, basket: visit(desk.shop, f"{prefix}-{number}", place, basket), number, basket)
            for number, basket in enumerate(baskets, 1)
        ]
        return [each.result() for each in visits]


def pieces(baskets: list[Basket]) -> Counter[str]:
    total: Counter[str] = Counter()
    for basket in baskets:
        total.update(basket)
    return total


def faults(there: Basket, promised: Counter[str], left: Basket) -> list[str]:
    """The items whose pieces do not add up."""
    return [
        f"{item}: {there[item]} were there, {promised[item]} are promised and {left[item]} are left"
        for item in there
        if there[item] != promised[item] + left[item]
    ]


def report(visits: list[Visit], there: Basket, left: Basket) -> None:
    wanted = pieces([each.basket for each in visits])
    promised = pieces([each.basket for each in visits if each.outcome == GOT_IT])
    print(f"{'item':<12}{'there':>7}{'wanted':>8}{'promised':>10}{'left':>6}")
    for item in there:
        print(f"{item:<12}{there[item]:>7}{wanted[item]:>8}{promised[item]:>10}{left[item]:>6}")
    print(f"\n{len(visits)} customers:")
    for outcome in (GOT_IT, TOO_SLOW, SOLD_OUT):
        print(f"{sum(each.outcome == outcome for each in visits):>5} {outcome}")
    print()
    for step in ("quote", "order"):
        times = sorted(1000 * each.seconds[step] for each in visits if step in each.seconds)
        if times:
            print(f"{step}: {statistics.median(times):.0f} ms for half of them, {times[-1]:.0f} ms at most")


def main(arguments: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--place", default="S001", help="where the goods come from (default: %(default)s)")
    parser.add_argument("--items", type=int, default=5, help="how many items are scarce (default: %(default)s)")
    parser.add_argument("--customers", type=int, default=200, help="(default: %(default)s)")
    parser.add_argument("--at-once", type=int, default=20, help="the shop's connections (default: %(default)s)")
    parser.add_argument("--keep", action="store_true", help="leave the orders open instead of cancelling them")
    options = parser.parse_args(arguments)

    shop = Shop()
    offers = [row for row in shop.call("ListStock") if row["LocationCode"] == options.place]
    items = sorted(row["ItemNo"] for row in offers if 2 <= row["AvailableQty"] <= 9)[: options.items]
    if not items:
        print(f"{options.place} offers nothing of which there are only 2 to 9 pieces.", file=sys.stderr)
        return 1

    there = shop.left(options.place, items)
    visits = rush(options.place, crowd(options.customers, items, random.SystemRandom()), options.at_once)
    left = shop.left(options.place, items)
    report(visits, there, left)
    placed = [each for each in visits if each.outcome == GOT_IT]
    wrong = faults(there, pieces([each.basket for each in placed]), left)

    if not options.keep:
        for each in placed:
            shop.call("CancelOrder", each.order_no, "make rush")
        wrong += [f"after cancelling: {fault}" for fault in faults(there, Counter(), shop.left(options.place, items))]
    print("\n".join(["", "WRONG:", *wrong]) if wrong else "\nEvery piece was promised once or is still there.")
    return 1 if wrong else 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except pymssql.Error as error:
        sys.exit(f"SQL Server: {error}")
